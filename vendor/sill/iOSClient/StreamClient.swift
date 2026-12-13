import ApprovalCore
import Foundation
import ImageIO
import Network
import QuartzCore
import Security
import UIKit
import StreamProtocol

/// One sudo challenge waiting for Face ID or a decline. The id is the 8-byte request id.
struct PhoneApprovalRequest: Identifiable, Equatable {
    let id: Data
    let challenge: Data
    let comparison: String
}

/// A Mac on the connect screen: one the network browser lists, one seen only over peer-to-peer
/// Wi-Fi (Direct: its Direct Wireless Connection is on and no network is shared), or a saved Mac
/// that neither browser lists (Remote: dialed at its saved addresses through the remote door).
/// Constructible, unlike NWBrowser.Result, so the DEBUG harness can seed the list.
struct FoundMac: Identifiable, Hashable {
    enum Route: String, Hashable { case network, direct, remote }

    let name: String
    /// The browser's endpoint; nil for a Remote row.
    let endpoint: NWEndpoint?
    let route: Route
    /// The saved Mac this row is: a network or Direct row whose TXT tag this device resolved, or
    /// a Remote row. Nil for any other Mac.
    let macID: String?
    /// A network or Direct row whose tag names no saved Mac, under the Bonjour name a saved Mac was
    /// last reached by: that Mac, taken by name alone (DiscoveryPolicy.rowMac). A tap dials it
    /// pinned to that Mac's key, as the automatic reconnect does, and its word is that Mac's. Not
    /// a sighting of the saved Mac (its Remote row stays), and no context menu: it may be a
    /// stranger's until its key says otherwise.
    let savedByName: String?
    /// The row's TXT record carries a recognition tag (any, a saved Mac's or not). A row whose tag
    /// names no saved Mac is never one (DiscoveryPolicy.rowMac, `reconnectMatches`). The record is
    /// the result's own, else the last one that result carried while its browser listed it
    /// (DiscoveryPolicy.rowRecords; a browser made again starts afresh), and so is `door`'s.
    let carriesTag: Bool
    /// How the Mac is reachable, the word at the end of a network or Direct row ("Wired", "Wi-Fi",
    /// "Direct"), or nil when the interfaces it was seen on do not say (DiscoveryPolicy.method), and
    /// for a Remote row. Only shown: which route a tap takes is `route`'s and `wired`'s.
    let method: DiscoveryPolicy.Method?
    /// The wired Ethernet interface the network browser saw the Mac on, which a tap, an automatic
    /// reconnect and a move dial it on first (DiscoveryPolicy.dialInterface, `wiredDial`): set
    /// exactly when a network row says "Wired", nil for the rest, which are dialled as listed.
    let wired: NWInterface?
    /// The Wi-Fi interface the network browser saw the Mac on (DiscoveryPolicy.wifiInterface), which
    /// a session that lost the cable dials it on (`wifiDial`); nil for none, for a Direct row and for
    /// a Remote row.
    let wifi: NWInterface?
    var linkInterface: NWInterface? = nil
    /// How the Mac's home door speaks, from its TXT record's `p` (HomeDoorTXT, docs/home-pairing-plan.md
    /// §7.3): plain, TLS for paired devices only, or TLS for any device. What a tap on the row and
    /// the automatic reconnect do follows from it (DiscoveryPolicy.homeDial). `.plain` for a Remote row.
    let door: DiscoveryPolicy.HomeDoor
    /// The row's word, and VoiceOver's label and hint for it (DiscoveryPolicy.rowWord): how the Mac is
    /// reachable, as before, or "Not paired", "Wired" for an unpaired Mac over the cable, "Update Sill".
    let homeWord: DiscoveryPolicy.RowWord

    init(name: String, endpoint: NWEndpoint?, route: Route, macID: String? = nil, savedByName: String? = nil,
         carriesTag: Bool = false, method: DiscoveryPolicy.Method? = nil, wired: NWInterface? = nil, wifi: NWInterface? = nil,
         door: DiscoveryPolicy.HomeDoor = .plain, homeWord: DiscoveryPolicy.RowWord? = nil, linkInterface: NWInterface? = nil) {
        self.name = name; self.endpoint = endpoint; self.route = route; self.macID = macID; self.savedByName = savedByName
        self.carriesTag = carriesTag
        self.method = method; self.wired = wired; self.wifi = wifi
        self.door = door; self.homeWord = homeWord ?? .method(method)
        self.linkInterface = wired ?? wifi ?? linkInterface
    }

    /// Reached over peer-to-peer Wi-Fi alone: the one kind of row connected with includePeerToPeer.
    var direct: Bool { route == .direct }
    /// The saved Mac a tap dials this row as: its tag's, else its Bonjour name's (`savedByName`).
    var savedID: String? { macID ?? savedByName }
    /// A network "Mac mini" and a Remote "Mac mini" are two rows. Names are unique per route
    /// (DiscoveryPolicy.rows lists a name once), Mac IDs among Remote rows.
    var id: String { route == .remote ? "remote:\(macID ?? name)" : "\(route.rawValue):\(name)" }
    /// The word at the end of its row: "Remote" for a saved Mac dialed away from home, else its home
    /// word (`homeWord`): how its Mac is reachable (`method`), "Not paired" or "Update Sill", or nil.
    var word: String? { route == .remote ? "Remote" : homeWord.word }
}

/// How the current connection runs (`Session.route`): set when it starts, again at `.ready` and by
/// a move to the network. A remote one's way in becomes `remoteRoute` (the Settings panel's route
/// line) and the saved Mac's `lastRoute` at its first window list; the rest reads `isRemote`.
enum SessionRoute: Equatable {
    case network
    /// Over peer-to-peer Wi-Fi (Direct Wireless).
    case direct
    /// Through the remote door.
    case remote(RemoteRoute)

    var isRemote: Bool { if case .remote = self { return true }; return false }
}

/// A remote session's way in, from the winning address and the path it took.
enum RemoteRoute: Equatable {
    case embeddedTailscale
    /// The path went through a tunnel: the VPN's service name when the address carried one.
    case vpn(String?)
    /// An internet-kind address (a port forward).
    case internet
    /// Anything else: an address reached directly (the tests' 127.0.0.1, a LAN address).
    case address

    /// Through a VPN or over the internet this device asks for at most 60 fps (§7.6): half the data
    /// of a 120 fps stream, on the link that is usually the slow part. By address (a LAN address,
    /// the tests' loopback) runs as at home.
    var capsFrameRate: Bool { self != .address }

    /// "through Tailscale", "through your VPN", "over the internet", "by address".
    var phrase: String {
        switch self {
        case .embeddedTailscale: return "through AppShare’s Tailscale connection"
        case .vpn(let name?): return "through \(name)"
        case .vpn(nil): return "through your VPN"
        case .internet: return "over the internet"
        case .address: return "by address"
        }
    }

    /// What `SavedMac.lastRoute` keeps: "Tailscale", "your VPN", "the internet", "by address".
    var saved: String {
        switch self {
        case .embeddedTailscale: return "Tailscale"
        case .vpn(let name?): return name
        case .vpn(nil): return "your VPN"
        case .internet: return "the internet"
        case .address: return "by address"
        }
    }
}

/// A copy list the Mac offered for one Dock app. The phone shows "Which <name>?" and sends nothing until a row is picked.
struct MacDockCopyOffer: Equatable {
    let offer: String
    let name: String
    let copies: [MacDockCopy]
    /// True in App Windows, where the pick chooses a window. False in Full Screen Mirror.
    let choosesWindow: Bool
}

/// Finds Macs over Bonjour, connects, and splits the byte stream into messages.
/// Frame callbacks fire on the network queue; published state hops to main.
final class StreamClient: ObservableObject {
    // Connection. The setters of what the connect screen shows are internal: the DEBUG harness
    // seeds them.
    @Published var status = StreamClient.lookingOnNetwork {
        didSet {
            #if DEBUG
            if status != oldValue { print("status: \(status)") }    // the simulator tests read the status line here
            #endif
        }
    }
    /// The connect screen's rows (DiscoveryPolicy.rows): every Mac the network browser lists, then
    /// those seen only over peer-to-peer Wi-Fi.
    @Published var macs: [FoundMac] = []
    @Published var connected = false {
        didSet {
            guard connected != oldValue else { return }
            if !connected { endBackgroundGrace() }
            DeviceIdleTimer.shared.update()          // auto-lock (PR #230)
            PictureInPictureHub.shared.update()      // Picture in Picture's offer (#291)
            MicrophoneHub.shared.update()            // the window the microphone goes from
        }
    }
    /// The nearby (peer-to-peer) browser runs: the status line says so, or under the hint the line
    /// in Search Nearby's place.
    @Published var searchingNearby = false
    /// No Mac listed after the network's first seconds: the connect screen says why, and offers
    /// Search Nearby while the nearby browser is not running.
    @Published var showsNearbyHint = false
    /// This connection runs over peer-to-peer Wi-Fi: the Settings panel warns that turning Direct
    /// Wireless off disconnects this device. It lasts only while the network does not list the
    /// Mac: once it has for 2 s the session moves there (`moveToNetworkIfListed`).
    @Published var connectedDirectly = false
    /// How the session's connection reaches the Mac, the word the Settings panel's readout ends in
    /// (DiscoveryPolicy.route): "Wired", "Wi-Fi" or "Direct", nil when its path does not say and
    /// while disconnected. It follows the connection that carries the session: read when it is
    /// ready, again when a move hands the session over, and on each path update of that
    /// connection that describes it (`followRoute`; the others keep the word). Shown, and read by
    /// `followBestPath` for the path the session runs on (the cable or Wi-Fi); the move from AWDL
    /// reads `connectedDirectly`. Never set on a remote session: its route line says how instead
    /// (`remoteRoute`), and such a session never follows a path here (DiscoveryPolicy.pathPlan).
    @Published var route: DiscoveryPolicy.Method? {
        didSet { if oldValue != route { clearMacSignIn() } }
    }
    /// A remote session's way in (the panel's route line, "Connected through Tailscale · 48 ms",
    /// the 60 fps request and the slow-link callout); nil at home and while disconnected. Set at
    /// its first window list, with `connected`.
    @Published var remoteRoute: RemoteRoute?

    // Remote access (StreamClient+Remote.swift). Published on main; the DEBUG harness seeds them.
    /// The Macs this device paired with (SavedMacs), persisted in `SavedMacs.defaultsKey`.
    private static let pairingAuthority = SavedMacAuthority(
        SavedMacs.decode(UserDefaults.standard.string(forKey: SavedMacs.defaultsKey)))
    private static let pairingsChanged = Notification.Name("AppShare.savedMacsChanged")
    private var fixtureMacs: [SavedMac]?
    var savedMacs: [SavedMac] {
        get { fixtureMacs ?? Self.pairingAuthority.snapshot }
        set {
            dispatchPrecondition(condition: .onQueue(.main))
            if savedMacsSeeded || mockDiscoveryEnabled {
                fixtureMacs = newValue
            } else {
                guard Self.pairingAuthority.replace(newValue) else { return }
                UserDefaults.standard.set(SavedMacs.encode(newValue), forKey: SavedMacs.defaultsKey)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.pairingsChanged, object: nil)
                }
            }
            objectWillChange.send()
            recheckMacSignInTrust()
            recheckPairedSessionTrust()
        }
    }

    private var mockDiscoveryEnabled: Bool {
        #if DEBUG
        mockDiscovery
        #else
        false
        #endif
    }

    func pairingAuthorization(_ target: SavedMacPairing) -> RemoteConnector.Authorization {
        let authority = fixtureMacs.map(SavedMacAuthority.init) ?? Self.pairingAuthority
        return { action in
            authority.withMac(target.macID) { mac in
                guard target.matches(mac) else { return false }
                action()
                return true
            }
        }
    }
    /// Custom group names assigned to saved Macs (ConnectionList), persisted in `ConnectionList.groupsKey`.
    @Published var macGroups: [String: String] = [:]
    /// Last-stream preview pictures for saved Macs (ConnectionList), stored in Caches/SillPreviews: those
    /// shown, which is none while the list shows (the files stay: `syncPreviews`).
    @Published var macPreviews: [String: UIImage] = [:]
    /// The style the shown pictures follow (`syncPreviews`); nil before the first look at launch.
    var previewStyle: ConnectionList.Style?
    /// This connection's latest kind 18: who the Mac is and how to reach it from afar. Verified
    /// against the pin when the Mac is a saved one; otherwise decoded unverified, shown in the
    /// panel's Away from home group and never saved.
    @Published var macInfo: MacInfo?
    /// This connection's Mac is a saved one: its kind 18 verified against the saved pin.
    @Published var macInfoSaved = false
    /// This connection's latest kind 18 when its signature checked, with the key that signed it:
    /// what tells a pairing made over this session (the overlay) whether it paired this very Mac.
    var macInfoVerified: (info: MacInfo, fingerprint: Data)?
    /// When this connection's first kind 18 arrived (the panel hides Away from home without one).
    @Published var macInfoAt: Date?
    /// Pairing, as the Add a Mac card, the home card and the overlay show it.
    @Published var pairing = PairingPhase.idle {
        didSet {
            #if DEBUG
            // The simulator gates read what the card or the overlay says here.
            if pairing != oldValue, case .failed(let p) = pairing { print("pairing: \(p.text)") }
            #endif
        }
    }
    /// The comparison's six digits while a pairing waits for both people to accept them
    /// (PairingCompareCode); nil otherwise. The cards show it in place of "Pairing with…".
    @Published var pairingCompare: PairingComparison?
    /// The pairing connection whose six digits are showing: Codes Match's answer, or its close
    /// (Don't Match, Cancel).
    var comparisonLine: ComparisonLine?
    /// A appshare://pair link from outside the app (Camera, Messages, simctl openurl): never acted on
    /// until the person confirms it.
    @Published var pendingLink: PairLink?
    @Published var connectionLinkPrompt: ConnectionLinkPrompt?
    var pendingConnectionLink: ConnectionLink.Target?
    var savedDialTarget: SavedMacPairing?

    // Pairing at home (StreamClient+Home.swift). Published on main.
    /// The ask a tap on a row that pairs first made, and what the Mac answered; the home card
    /// follows it.
    @Published var homeAsk: HomeAsk?
    /// The home door's pairing dial in flight (an ask, or a proof): one at a time.
    var homeDialer: HomeDialer?
    /// The Cancel of an ask the Mac answered "shown", on its way to the Mac (`withdrawAsk`): kept
    /// here until it is done, beside whatever the next tap dials.
    var homeWithdrawal: HomeDialer?
    /// Pair This iPad…'s ask over a session at home that speaks TLS (`askOverStream`): the line the
    /// overlay shows under its title, from what the Mac answered; nil over any other session, where
    /// kind 21 asks as before (a plain door always opens a window for it).
    @Published var overlayAskLine: String?
    /// That ask's dial while it runs, and, once the Mac showed a code for it, where the overlay's
    /// Cancel withdraws it (`endOverlayAsk`).
    var overlayAskDialer: HomeDialer?
    var overlayAskShown: (target: HomeDialer.Target, key: Data)?
    /// Rows taken by their Bonjour name alone (a tap's or the automatic reconnect's) whose key was
    /// another's (-9808): the reconnect skips them until a session connects (docs/home-pairing-plan.md §7.3).
    var pinRefusedRows = Set<String>()
    #if DEBUG
    /// `-SillTapRow <prefix>`: the first network or Direct row whose name starts so is tapped once,
    /// as soon as it is listed (the gates drive no UI).
    var pendingTapRow = UserDefaults.standard.string(forKey: "SillTapRow")
    /// `-SillOverlayCode` was typed (once per launch).
    var overlayCodeTyped = false
    #endif

    /// The connect screen's idle status lines: only these follow the nearby search and Local Network
    /// access (updateDiscovery); any other status (a disconnect, a failure) stays as it was set.
    static let lookingOnNetwork = "Looking for Macs on this network"
    static let lookingNearby = "Looking for Macs on this network and nearby"
    static let allowLocalNetwork = "To find your Mac, allow Local Network for AppShare in Settings."

    // Switcher catalog, as the host sends it. Published on main.
    @Published var macName = ""
    /// The sudo challenge on screen. One at a time. A decline sends an empty frame and types nothing.
    @Published var phoneApproval: PhoneApprovalRequest?
    /// StreamScreen counts itself while it is on screen, so ContentView does not stack a second sheet.
    @Published private(set) var approvalPresenterCount = 0
    private var approvalHandled = Data()
    private var approvalNonce = ApprovalNonceMemory()
    @Published var windows: [WindowInfo] = []          // front to back, in the host's order
    /// The device's own arrangement of the bar (press, hold and drag), persisted per Mac. Windows
    /// the user has not arranged follow in the host's order.
    @Published private(set) var windowOrder: [UInt32] = []
    /// When the Desktop was last picked on the device's own initiative (see the window list).
    private var lastAutoDesktop: TimeInterval?
    private var sinceLastAutoDesktop: TimeInterval {
        lastAutoDesktop.map { ProcessInfo.processInfo.systemUptime - $0 } ?? .infinity
    }
    /// `choicesSent` right after that request: a pick, a launch or a pick made again after a move moves
    /// it on, and then the re-check stands down (DiscoveryPolicy.autoDesktop's `choseSinceLastAuto`).
    private var choicesAtLastAuto = 0
    /// The one re-check of the Desktop (DiscoveryPolicy's `askIn`) waiting for the spacing to end, set
    /// when a list within the spacing still says nothing streams after this device's own request.
    /// Cancelled by the next automatic request (its spacing is over) and at a session's end or move.
    private var desktopRecheck: DispatchWorkItem?
    private weak var deferredAutomaticDesktopOwner: NWConnection?
    private var closedWindowDesktop: DiscoveryPolicy.ClosedWindowDesktop?
    /// DEBUG `-SillNoAutoDesktop 1`: the device never picks the Desktop by itself, so a live gate's
    /// session streams nothing and no host encodes (a test host's software encoder included) while
    /// it runs. Always false in a Release build.
    #if DEBUG
    private static let noAutoDesktop = UserDefaults.standard.bool(forKey: "SillNoAutoDesktop")
    #else
    private static let noAutoDesktop = false
    #endif
    /// Picks and launches sent from this device (main thread). The automatic Desktop request that
    /// waits out a closed window stands down if this moved meanwhile: the user chose something,
    /// and the host cannot tell that request from a Desktop tap, so it could replace the choice.
    private var choicesSent = 0
    private struct PendingManualSource {
        let pairing: SavedMacPairing?
        var intent: DiscoveryPolicy.ManualSourceIntent
    }
    private var pendingManualSource: PendingManualSource?
    private struct ConfirmedManualInput {
        let owner: NWConnection
        let pairing: SavedMacPairing?
        let choice: Int
        let source: StreamSource
        let window: DiscoveryPolicy.ManualWindow?
        let display: Int?
        let deadline: TimeInterval
    }
    private var manualInput = ManualSourceInputBuffer()
    private var confirmedManualInput: ConfirmedManualInput?
    private var queuedManualInput: UUID?
    var manualInputWaiting: Bool { manualInput.waitingForSource }
    private var queuedManualSource: UUID?
    private var manualSourceWake: (at: TimeInterval, work: DispatchWorkItem)?
    /// An unresolved or expired choice must not restore the source the user left.
    private var manualSourceUnconfirmed = false
    private var confirmedManualWindow: WindowInfo?
    private var lastUnconfirmedManualSource: PendingManualSource?
    @Published var active: StreamSource = .none {
        didSet {
            // The pointer sprite shows nothing while nothing streams.
            let streaming = active != .none
            if presence.streaming != streaming {
                presence.streaming = streaming
                renderPointer()
            }
            if active != oldValue {
                invalidateQuitSharedApp()
                DeviceIdleTimer.shared.update()          // auto-lock (PR #230)
                PictureInPictureHub.shared.update()      // Picture in Picture's offer (#291)
            }
        }
    }
    @Published var thumbnails: [UInt32: UIImage] = [:] // by window ID
    @Published private(set) var scopedThumbnails: [UInt32: UIImage] = [:]
    @Published private(set) var siblingWindowPreviews: Bool?
    @Published var icons: [String: UIImage] = [:]      // by bundle ID
    @Published var apps: [AppInfo] = []                // installed apps, for "All apps"

    // The Mac's streaming settings (kinds 16 and 17; see the Host settings section below and
    // HostSettingsLedger.swift). Published on main.
    /// What the Settings panel shows: the Mac's last state on this connection with this device's
    /// unanswered picks laid over it. Internal setter: the DEBUG harness seeds it.
    @Published var settings = SettingsLedger()
    /// "Mac mini didn't answer. Try again.", shown inline in the panel; the next pick or answer clears it.
    @Published var settingsProblem: String?
    /// Bumped once per answer that refused something: the panel plays the warning haptic and
    /// announces it.
    @Published var settingsRefusals = 0
    /// When this connection became ready (a remote one: its first window list, since with TLS 1.3
    /// the device is ready before the Mac has judged its certificate); nil while disconnected. The
    /// panel gives the first state two seconds before it calls the Mac an older one.
    @Published var connectedAt: Date?
    /// The next pick's token: strictly increasing for the life of the process, never reset, so an
    /// answer can never be taken for one to an earlier connection's pick.
    private var settingsToken = 1
    /// The pending picks' timeout check (one at a time, for the oldest).
    private var settingsExpiry: DispatchWorkItem?
    /// The worst round trip of the last second that had a pong (`linkStats.rtt.max`), for the pick
    /// timeout. Kept across seconds without one: a stalled slow link reports no rtt at all, and
    /// that must not shrink the timeout back to 4 s. Nil until measured; cleared on tear-down. Read by
    /// the clipboard's Paste too (ClipboardPolicy.receiptWait).
    private(set) var lastRttMaxMs: Int?
    #if DEBUG
    /// Harness `pending` case: the mock never answers and never times out.
    var mockFrozen = false
    /// The harness's settings cases at home over TLS (`paired`, `pairedoff`, `openpair`): the
    /// mock's session counts as one (`sessionAtHomeOverTLS`), having none of its own.
    var mockHomeTLS: Bool?
    /// The harness's remote cases: one second's numbers, as the network queue would publish them,
    /// and whether five of them made a slow link.
    func showMockLinkStats(_ stats: LinkStats, slow: Bool = false) { linkStats = stats; slowLink = slow }
    #endif

    // The Mac's menus (kinds 24, 25 and 27; see the Mac's menus section below, MacMenuState.swift
    // and MacMenuElements.swift). Main thread.
    /// This connection's menus: the Mac's top level (the streamed app's menu bar), the menus this
    /// device asked for and waits on, and the choices it sent. Reset on every tear-down.
    @Published private(set) var menus = MacMenuState()
    private struct QuitSharedAppConfirmation {
        let id = UUID()
        let row: MacMenuState.Row
        let owner: NWConnection
        let source: StreamSource
        let scope: String
    }
    @Published private var quitSharedAppConfirmation: QuitSharedAppConfirmation?
    private var quitSharedAppEpoch: UInt64 = 0
    var quitSharedAppConfirmationID: UUID? { quitSharedAppConfirmation?.id }
    /// Each opened menu's completion, by its key, until `menus` settles it: exactly once.
    private var menuCompletions: [Int: (MacMenuState.Content) -> Void] = [:]
    private var menuKey = 0
    /// The next kind 25 or 27's token: strictly increasing for the life of the process, never reset,
    /// as the settings' are, so an answer can never be taken for one to an earlier connection's.
    private var menuToken = 1
    /// The waiting fetches' timeout check (one at a time, for the oldest).
    private var menusExpiry: DispatchWorkItem?
    #if DEBUG
    /// What each waiting completion opened, for the console ("menus: File (2) in 41 ms, 24 items").
    private var menuAsked: [Int: (title: String, id: String, at: Double)] = [:]
    /// The harness's Mac menus (`-SillMacMenu`): what the mock Mac answers its fetches and choices with.
    var mockMenus: MockCatalog.MacMenus?
    /// `-SillMenuPress` has run on this client.
    private var menuPressArgumentDone = false
    #endif

    /// Pixel size of the frames the host is sending, from the HEVC parameter sets. Input positions
    /// are fractions of this, so the overlay needs it to letterbox touches the way the layer does.
    /// Known: the picture has come, for Picture in Picture's offer (#291).
    @Published var videoSize: CGSize = .zero {
        didSet { if (videoSize == .zero) != (oldValue == .zero) { PictureInPictureHub.shared.update() } }
    }
    // The pointer sprite (docs/pointer-visibility-plan.md §7.3; the rules are PointerPresence.swift's).
    // One sprite in the display view shows the Mac's pointer while the Mac, or another device, moved it
    // last (kind 26 says where), and this device's own only for the portrait trackpad (and the Pencil,
    // with Q2's flip). None of it is @Published: a SwiftUI re-render per move is the lag the sprite
    // exists to avoid, so `renderPointer` hands it straight to the view. Main thread, but the feed.
    /// What the sprite shows: the feed as main last read it, this device's own pointer (`presence.own`,
    /// written only by `setOwnPointer`: the trackpad's cursor or the Pencil's position, nil after a
    /// finger on the stream, typing, a key or the iPad's own pointer), the layout and whether anything
    /// streams (`active`).
    private(set) var presence = PointerPresence()
    /// The network queue's half: who moved the pointer last as this device knows it (its own input,
    /// the Mac's fresh reports), where the Mac's pointer is, the anchor and the pad's re-seeds.
    /// Written on `queue` (and reset on main), read on main; lock-protected.
    private let pointerFeed = PointerFeed()
    /// Where the sprite's tip goes, a fraction of the video frame, or nil to hide it: the display
    /// view's `setPointer`, set by `StreamView.wirePointer`. Up to 120 times a second. Main thread.
    var onPointerChange: ((CGPoint?) -> Void)?
    /// Something that may move the Mac's caret is about to go to the Mac: a click or a key going down
    /// (TextInputRules.movesCaret), whichever view sent it, a pick, a launch, a window's button, a menu
    /// item or a gesture. Called before it is queued, so what the stream screen's input view sends of a
    /// composition still in progress goes out first, where the caret still is; the view then forgets what
    /// it remembers of what was typed (InputOverlayProxy.caretMayHaveMoved, #138). Typed text never calls
    /// it, a Return or a Tab among it neither: the input view keeps what was typed, and what came before
    /// the Return final (TextComposition.fence). Set by StreamScreen. Main thread.
    var onCaretMayMove: (() -> Void)?
    /// Q1's flip only (`PointerPresence.trackpadLinger`): the one timer that re-renders when the
    /// trackpad's pointer is due to go. Idle while the linger is nil, as it is by default.
    private var lingerRender: DispatchWorkItem?
    #if DEBUG
    /// The DEBUG console's pointer lines (§7.8), on `queue`: when each "ignored" line last printed
    /// (at most once a second each), and whether this session has heard the Mac yet.
    private var pointerStaleLoggedAt = -Double.infinity
    private var pointerRestatementLoggedAt = -Double.infinity
    private var pointerHeard = false
    #endif
    /// When this device last sent the Mac input (`sendInput`; systemUptime). Not @Published: the
    /// tour's rule reads it when it decides. Main thread.
    var lastInputAt: Double?
    /// When the person last sent the Mac input: every input `lastInputAt` counts but the device's own
    /// move of its pointer to a new frame's middle (`pointerFrameChanged`), which nobody at the device
    /// made. The device's auto-lock hold reads it (DeviceIdleTimer; DeviceIdlePolicy.Uses.input).
    /// Main thread.
    private(set) var lastPersonInputAt: Double?
    /// The start of this session as the person started it, carried across the automatic reconnect's
    /// (DeviceIdlePolicy.sessionStart; systemUptime), for the device's auto-lock hold. Main thread.
    private(set) var personSessionAt: Double?
    /// When the person last used one of the stream screen's controls, by whatever means: a tap, or
    /// VoiceOver's double tap, Switch Control, Voice Control or Full Keyboard Access, none of which
    /// makes a touch (a pick, a launch, a window's command or place in the bar, a settings change;
    /// StreamScreen stamps its own buttons with `noteAction`). systemUptime, not @Published: the
    /// tour's rule reads it when it decides. The device's own requests (the Desktop at a
    /// connection's start) are not the person's and leave it alone. Main thread.
    private(set) var lastActionAt: Double?
    func noteAction() {
        lastActionAt = ProcessInfo.processInfo.systemUptime
        DeviceIdleTimer.shared.used()
        PictureInPictureHub.shared.used(self)     // with several windows, the one used last offers it (#291)
        MicrophoneHub.shared.used(self)           // …and sends the microphone
    }
    /// The tour owns input during the handoff from Settings and while a card is on screen.
    /// The one input the device makes on its own, the pointer's move to the middle of a new frame
    /// size (`pointerFrameChanged`), waits for the pause to end, and goes then only if this device
    /// still has the pointer and its own still shows (the Mac, or another device, may have taken it
    /// since). Cleared with the session.
    /// Main thread.
    var inputPaused = false {
        didSet {
            if inputPaused != oldValue {
                inputGrantRevision &+= 1
                objectWillChange.send()
            }
            if !oldValue, inputPaused {
                cancelScopedDivider()
                invalidateQuitSharedApp()
            }
            if oldValue, !inputPaused { releaseOwedPointerMove() }
        }
    }
    /// The viewer's presented controls own the keyboard until they leave.
    var inputModalBlocked = false {
        didSet { if inputModalBlocked != oldValue { inputGrantRevision &+= 1 } }
    }
    private var inputGrantRevision: UInt64 = 0
    /// A pointer move `pointerFrameChanged` held back while input was paused, or while Picture in Picture
    /// showed the picture outside Sill's window (`deviceInputHeld`).
    private var pointerMoveOwed = false

    /// The pointer move `pointerFrameChanged` held back, once nothing holds the device's own input any more
    /// (the tour gone, Sill's window in front again): only if this device still has the pointer and its own
    /// still shows (the Mac, or another device, may have taken it since), and only with its window in front,
    /// never as Picture in Picture stops while Sill is away (#291). Main thread.
    private func releaseOwedPointerMove() {
        guard pointerMoveOwed, !deviceInputHeld, sceneInFront else { return }
        pointerMoveOwed = false
        presence.follow(pointerFeed.current)
        guard presence.recentresOnNewFrame(now: ProcessInfo.processInfo.systemUptime), let p = presence.own else { return }
        sendInput(.pointer(.move, x: Double(p.x), y: Double(p.y)), byPerson: false)
    }
    /// What the automatic tour decided (TourPolicy.nextSession): this session's, kept here rather
    /// than with the stream screen, which goes with its session, so the automatic reconnect's
    /// session can go on with it. StreamScreen reads and writes it. Main thread.
    var tourSession = TourSession()

    /// A session is connected (markConnected, remoteSessionReady), `reconnected` when the automatic
    /// reconnect made it: the tour's decision and the device's auto-lock hold both carry the session
    /// before it then, and start afresh for a session the person started. Main thread.
    func sessionConnected(reconnected: Bool) {
        if reconnected, let owner = connection, let previous = reconnect?.backgroundSource {
            backgroundWindowToResume = (owner, previous)
        } else {
            backgroundWindowToResume = nil
        }
        startTourSession(reconnected: reconnected)
        personSessionAt = DeviceIdlePolicy.sessionStart(previous: personSessionAt, reconnected: reconnected,
                                                        now: ProcessInfo.processInfo.systemUptime)
    }

    /// A session is connected: the automatic reconnect's goes on with the last one's tour decision
    /// (TourPolicy.nextSession), any other decides afresh. Main thread.
    func startTourSession(reconnected: Bool) {
        tourSession = TourPolicy.nextSession(after: tourSession, reconnected: reconnected)
        #if DEBUG
        if tourSession.decided {
            let layouts = [TourLayout.landscape, .portrait, .phone].filter { tourSession.offered.contains($0) }.map(\.rawValue)
            print("tour: the automatic reconnect's session keeps the last one's decision (decided in: \(layouts.joined(separator: ", ")))")
        }
        #endif
    }
    /// The last Viewport this session requested, so the local-cursor flag can be re-sent without
    /// re-measuring; nil once the session ends (`forgetViewport`). Main thread.
    var lastViewport: Viewport?
    /// The panel StreamScreen measured. A custom Virtual Desktop size is not stored here.
    var measuredPanel: Viewport?
    /// The connection whose latest list advertised Virtual Desktop. Another connection does not inherit it.
    weak var virtualDesktopConnection: NWConnection?
    /// The user chose one of the bounded custom sizes for that connection. Nil keeps the panel.
    var virtualDesktopCustomSize: (width: Double, height: Double)?
    static let virtualDesktopCustomChoices: [(width: Double, height: Double)] = [(1280, 800), (1600, 900), (1920, 1080)]
    // Scope the extension to the connection that advertised it. Main thread.
    weak var scopedViewportConnection: NWConnection?
    var scopedViewportNeedsRetry = false
    private weak var scopedScrollConnection: NWConnection?
    @Published private(set) var scopedDivider: ScopedDivider?
    private weak var scopedDividerConnection: NWConnection?
    private var scopedDividerStroke: ScopedDividerDrag?
    private var scopedDividerEpoch = 0

    // The Mac's sound (kind 43; docs/audio-plan.md §7.5, StreamClient+Audio.swift, AudioOutput).
    /// This device's mute, the Settings panel's Mute switch (right under Send Audio; off by default): local, remembered
    /// (`Sill.soundMuted`; the switch saves it through `setSoundMuted`), never sent to the Mac. Main thread.
    @Published var soundMuted = UserDefaults.standard.bool(forKey: StreamClient.soundMutedKey) {
        didSet { if soundMuted != oldValue { sound.setMuted(soundMuted) } }
    }
    @Published var scopedAudioGrant: String?
    @Published var scopedAudioPlaying = false
    @Published var scopedVoiceChatOn = false
    @Published var scopedMicrophoneGrant: String?
    @Published var scopedMicrophoneConsent: String?
    @Published var scopedMicrophoneRequest: ScopedMicrophoneRequest?
    var scopedMicrophoneClaimOwed = false
    struct ScopedMicrophoneRequest {
        let id = UUID()
        let micGrant: String
        let audioGrant: String?
        var permissionGranted = false
    }
    /// Whether the Mac had sound (`macHasSound`) when a move handed the session over: the panel's Mute
    /// switch stays until the new connection's first kind 16 says (the same Mac). Nil outside a move. Main.
    var soundAcrossMove: Bool?
    /// The sound's output: its queue, the playout, the decoder and the engine. The panel's refresh is
    /// this device's screen's, as the viewport reads it (`screenMaximumFPS`: the scene's screen, not
    /// `UIScreen.main`), once, as the client is made on the main thread.
    let sound = AudioOutput(refresh: 1 / Double(StreamClient.screenMaximumFPS()))

    /// The Mac's current cursor image (hotspot and size in points), for the pointer sprite, whichever
    /// pointer it shows. Not @Published for the same reason as `presence`. Main thread.
    struct CursorShape { let image: UIImage; let hotspot: CGPoint; let size: CGSize }
    var cursorShape: CursorShape? { didSet { onCursorShapeChange?(cursorShape) } }
    var onCursorShapeChange: ((CursorShape?) -> Void)?
    /// On `queue`: the kind 50 just read, until the kind 14 it comes before.
    private var pendingCursorKind: CursorKind?

    /// What this device measured over the last second: frames, frame age and round trip. The
    /// network queue closes a window every second while connected and publishes it here; nil
    /// before the first one closes and after a disconnect. The HUD shows it, and
    /// `ClientStatsReporter` sends each one to the host exactly once. Main thread.
    @Published private(set) var linkStats: LinkStats?

    /// The Settings panel's slow-link callout (docs/remote-access-plan.md §7.11): on a remote route,
    /// the median of the last five one-second round-trip medians is over 250 ms
    /// (`isSlowLink`). Main thread.
    @Published private(set) var slowLink = false
    /// The last five seconds' round-trip medians that had a pong, oldest first. Main thread.
    private var recentRttMedians: [Int] = []

    /// One second of measurements.
    struct LinkStats: Equatable {
        /// Frames received per second, frames discarded while waiting for a keyframe included.
        var fps: Int
        /// Host encode output → received here, over every frame of the second. Assumes synced
        /// clocks; it is the transport part of latency, not glass-to-glass. nil: no frame arrived.
        var frameAge: MedianMax?
        /// Ping round trips, over the pongs that came back during the second. nil: none did.
        var rtt: MedianMax?
        /// The Mac's sound: how far it trailed the picture over the last second the sound closed (ms,
        /// -1 for one with none played), and the packets too late to play since the last report; both
        /// nil before any sound played this session (ClientStats' `audioBehindMs`, `audioLate`).
        var soundBehindMs: Int? = nil
        var soundLate: Int? = nil
    }

    /// The typical and the worst of one second's samples, in whole milliseconds.
    struct MedianMax: Equatable {
        let median: Int
        let max: Int

        /// nil for no samples: a second without a frame or a pong must not read as a fast one.
        init?(_ samples: [Double]) {
            guard !samples.isEmpty else { return nil }
            let sorted = samples.sorted()
            let mid = sorted.count / 2
            let median = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
            self.median = Int(median.rounded())
            self.max = Int(sorted[sorted.count - 1].rounded())
        }
    }

    /// Picture in Picture for this window's session (#291, docs/picture-in-picture-plan.md): AVKit's
    /// controller on the display view's layer, made only once the picture is offered (the switch on), and
    /// what it does to the session. Main thread.
    private(set) lazy var pictureInPicture = PictureInPicture(client: self)
    /// Its state as the client last heard it (`pictureInPictureChanged`): what counts as watched, heard and
    /// running reads it. Main thread.
    private(set) var pictureInPictureState = PictureInPicturePolicy.State.off

    /// When the device asks the Mac for a keyframe after its picture was interrupted (issue #101).
    /// Main thread.
    private var keyframeRecovery = KeyframeRecovery()
    /// The next look at the recovery: an ask the spacing holds back, when it is due, or an ask that is
    /// out, when its keyframe is overdue. Main thread.
    private var keyframeAskWork: DispatchWorkItem?

    /// The one display view for the whole session. Landscape and portrait both host it, so a
    /// rotation reparents the same layer (and its last decoded image) instead of creating a fresh
    /// view that would sit black until the next keyframe, up to 4 s later. Main thread.
    private(set) lazy var displayView: HEVCDisplayView = {
        let view = HEVCDisplayView(frame: .zero)
        view.renderQueue = queue
        view.onVideoSize = { [weak self] size in self?.videoSize = size }
        // The picture interrupted, then back (HEVCDisplayView.checkLayer): KeyframeRecovery decides
        // when to ask the Mac for a keyframe, which a still window never sends by itself.
        view.onNeedsKeyframe = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.keyframeRecovery.interrupted(now: ProcessInfo.processInfo.systemUptime)
                self.considerKeyframeAsk()
            }
        }
        view.onPictureBack = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                // A keyframe that comes while the window is away is the background's (KeyframeRecovery).
                self.keyframeRecovery.pictureBack(now: ProcessInfo.processInfo.systemUptime, active: self.pictureActive)
                self.keyframeAskWork?.cancel(); self.keyframeAskWork = nil
            }
        }
        let canPreserveScopedImage = UIDevice.current.userInterfaceIdiom == .pad
        onParameterSets = { ps, sameGrant in view.apply(ps, preservingImage: canPreserveScopedImage && sameGrant) }
        onFrame = { data, isKey in view.enqueue(data, isKeyframe: isKey) }
        onBlank = { view.blank() }
        onScopedPictureChange = { view.beginScopedPictureChange() }
        onPiPSource = { view.setPiPSource($0, locking: $1) }
        return view
    }()
    /// On `queue`: the picture removed until the next keyframe (a locked Mac, docs/locked-mac-plan.md).
    /// Nil until the display view exists: then there is no picture to remove.
    var onBlank: (() -> Void)?
    private var onScopedPictureChange: (() -> Void)?
    private var onPiPSource: ((PiPPictureOwner?, Bool) -> Void)? {
        didSet { queue.async { [weak self] in self?.applyPiPOwner() } }
    }
    // The catalog can precede or follow the new producer's first keyframe.
    // Both inputs are scoped to the socket whose reader delivered them.
    private weak var pipReader: NWConnection?
    private var pipProducer: PiPPictureOwner?
    private var pipCatalog: (source: StreamSource, display: Int?) = (.none, nil)

    private func applyPiPOwner(locking: Bool = false) {
        let matches = pipProducer?.matches(source: pipCatalog.source, display: pipCatalog.display) == true
        onPiPSource?(matches ? pipProducer : nil, locking)
    }

    var onParameterSets: ((ParameterSets, _ sameGrant: Bool) -> Void)? {
        didSet {
            // The display view is only created once the UI switches to the stream screen, which
            // can land after the host's parameter sets have already arrived. Replay the last ones
            // so a stream that is already running is not stuck waiting for the next set.
            let callback = onParameterSets
            queue.async { [weak self] in
                guard let self, let callback else { return }
                if let ps = self.lastParameterSets { callback(ps, false) }
                if self.incomingPictureScope != nil || self.incomingMirrorInputPicture != nil {
                    self.send(.keyframeRequest, Data())
                }
            }
        }
    }
    private var onFrame: ((_ data: Data, _ isKeyframe: Bool) -> Bool)?

    // Discovery (main thread). Two browsers: the network one always runs and never uses
    // peer-to-peer; the nearby one runs only when DiscoveryPolicy says, never while connected.
    // Both read the TXT record, whose `r` tag names a saved Mac whatever its Bonjour name.
    /// `_appshare._tcp`. DEBUG `-SillServiceType _appsharetest._tcp`: the browsers look for that type
    /// instead, so a test host registered with SILL_TEST_SERVICE_TYPE shows as a real row with its
    /// TXT record, and no real Mac is listed (the Debug build's Info.plist declares it).
    static var serviceType: String {
        #if DEBUG
        if let type = UserDefaults.standard.string(forKey: "SillServiceType"), !type.isEmpty { return type }
        #endif
        return "_appshare._tcp"
    }
    private var networkBrowser: NWBrowser?
    private var nearbyBrowser: NWBrowser?
    /// A browse result and the browser that delivered it, by its number (`browsersMade`).
    private struct Listing {
        let result: NWBrowser.Result
        let browser: Int
    }
    /// What the rows are read from (DiscoveryPolicy.browserResults): each browser's own results, and
    /// while a browser made again settles, those of the one it replaced beside them.
    private var networkResults: [Listing] = []
    private var nearbyResults: [Listing] = []
    /// The TXT record each result those show is read with (DiscoveryPolicy.rowRecords): its own, else
    /// the last one it carried while its browser listed it. Keyed by the browser that delivered it as
    /// well as the service, so a browser made again reads its own results with what it delivers
    /// itself, and the records of the one it replaced serve only that one's results while they are
    /// shown beside them: the replaced browser may have been suspended, its connection defunct, and
    /// reported no removal.
    private var rowRecordMemory: [DiscoveryPolicy.RowRecordKey: DiscoveryPolicy.RowRecord] = [:]
    /// Browsers made so far, of either kind; each browser's results carry its number.
    private var browsersMade = 0
    /// The two browsers across their rebuilds (issue #69): iOS makes a suspended app's connection to
    /// mDNSResponder defunct, so each is made again on the return from the background and after it
    /// fails (DiscoveryPolicy.rebuildBrowser).
    private enum BrowserKind: String { case network, nearby }
    private struct BrowserLife {
        /// When the running browser was made.
        var startedAt = 0.0
        /// Its failures in a row (DiscoveryPolicy.browserFailures), and when the last came while it
        /// waits to be made again; nil while it runs.
        var failures = 0
        var failedAt: Double?
        /// Its own results, and those of the browser it replaced, shown beside them until `settleEnds`.
        var fresh: [Listing] = []
        var kept: [Listing] = []
        var settleEnds: Double?
        /// The rebuild a failure waits for, and the settle's end.
        var rebuildWork: DispatchWorkItem?
        var settleWork: DispatchWorkItem?
        #if DEBUG
        /// Browsers of this kind made so far (`-SillBrowserFail`).
        var made = 0
        #endif
    }
    private var networkLife = BrowserLife()
    private var nearbyLife = BrowserLife()
    /// `startBrowsing` has run: this client looks for Macs (the harness's mock clients never do).
    private var browsing = false
    /// The app is in the background (UIApplication's notifications). Main thread.
    private var appInBackground = UIApplication.shared.applicationState == .background
    /// Sill runs as in the foreground (PictureInPicturePolicy.running): the app is not in the background, or
    /// this window's picture is in Picture in Picture, which keeps it running (#291). The automatic reconnect
    /// dials a listed row, and a failed browser is made again, only then (issue #69); and a return from a
    /// stay in the background that Picture in Picture covered throughout is no return from the background:
    /// iOS never suspended the app, so no browser is made again (`cameForward`). Main thread.
    private(set) var appInForeground = UIApplication.shared.applicationState != .background
    private var backgroundGrace: (id: UIBackgroundTaskIdentifier, visit: UUID, connection: NWConnection,
                                  pairing: MacTerminalSessionStore.Pairing)?
    #if DEBUG
    /// `-SillBrowserFail N`: each of the first N network browsers is reported failed with
    /// kDNSServiceErr_DefunctConnection (-65569) half a second after it starts, as iOS reports a
    /// suspended app's: the simulator's browsers use the Mac's own mDNSResponder, which never makes an
    /// app's connection defunct.
    private static let browserFailCount = UserDefaults.standard.integer(forKey: "SillBrowserFail")
    /// The automatic reconnect's last "next dial" line on the console, so that each prints once.
    var lastRedialNote: String?
    #endif
    /// Launch, the last connection ending, or Local Network access coming back: the network gets its
    /// first seconds from here.
    var searchingSince = ProcessInfo.processInfo.systemUptime
    /// Search Nearby tapped since the last connection.
    var askedNearby = false
    enum LocalNetworkAccess { case checking, ready, denied }
    @Published var localNetworkAccess: LocalNetworkAccess = .checking
    var localNetworkDenied: Bool { localNetworkAccess == .denied }
    /// The policy's next look (its 3 s mark).
    private var discoveryRecheck: DispatchWorkItem?
    /// When each Direct row was first seen as one (DiscoveryPolicy.directSince): an automatic
    /// reconnect takes a Direct row only once it has stayed Direct for `directWait`.
    var directSince: [String: Double] = [:]
    /// What the network browser has shown of each Mac, by Bonjour name (DiscoveryPolicy.sightings):
    /// an automatic reconnect does not take a Mac's Direct row within `networkGrace` of the network
    /// last listing it, and a session over AWDL moves to the network once it has listed the Mac for
    /// `moveAfter`.
    var sightings = DiscoveryPolicy.NetworkSightings()
    /// A move under way: the connection opened beside the session's, until it has shown it reaches
    /// this session's host and takes over (`finishMove`), or gives up (`moveEnded`), and what the
    /// move is for. A session at home follows its path (DiscoveryPolicy.pathPlan); a remote one moves
    /// only home, once the network lists its Mac (`moveHomeIfListed`).
    private var moving: Move?
    private struct Move {
        let connection: NWConnection
        let owner: NWConnection
        let kind: MoveKind
        var checked: CheckedMoveAttempt? = nil
        var checkedDeadline: DispatchTime? { checked?.receipt.deadline }
    }
    private struct CheckedMoveAttempt {
        let token: UUID
        let receipt: RemoteDialPolicy.LinkMoveReceipt
        let authorize: RemoteConnector.Authorization
    }
    /// What a move does: brings a session over AWDL to the network (`fromDirect`,
    /// `moveToNetworkIfListed`), or, `followBestPath`'s, one over Wi-Fi to the cable that came
    /// (`toCable`) or one over the cable that went to Wi-Fi (`toWifi`), or brings a session through the
    /// remote door home to the network door once the network lists its Mac (`fromRemote`,
    /// `moveHomeIfListed`, docs/remote-bundle-plan.md §7).
    private enum MoveKind { case fromDirect, toCable, toWifi, fromRemote }
    /// A move is under way, or carries on a session whose connection has gone (`sessionDead`): the
    /// automatic reconnect (StreamClient+Remote's `reconnectIfListed`) never runs meanwhile, so it
    /// cannot dial beside the move. Main thread.
    private typealias LinkDestination = (route: RemoteConnector.BonjourRoute, candidate: RemoteDialPolicy.Candidate)
    private struct LinkMove {
        let token = UUID()
        let owner: NWConnection
        let pairing: SavedMacPairing
        let kind: MoveKind
        // Up to three seconds for DNS, with the existing five-second transport budget.
        let deadline = DispatchTime.now() + 8
        var attempts: RemoteDialPolicy.LinkMoveAttempts<LinkDestination>?
    }
    private var linkMove: LinkMove?
    var moveUnderWay: Bool { moving != nil || linkMove != nil || sessionDead }
    /// When this session's last move from AWDL started, so one that did not complete waits `moveRetry`.
    private var lastMoveAttempt: Double?
    /// The move's look at the moment the network row has been listed for `moveAfter`.
    private var moveCheck: DispatchWorkItem?
    /// This connection has delivered a window list, and the host's launch ID it carried
    /// (`WindowList.launchID`; nil from an older host): a move hands the session only to a
    /// connection whose first list names the same host (`moveProbed`), so none starts before.
    @Published private(set) var sessionListed = false
    private var sessionHost: String?
    /// The network listing (its `sightings.since`) a move found to be another Mac: not tried again
    /// while it lasts (DiscoveryPolicy.moveToNetwork).
    private var refusedListing: Double?

    // The move home (docs/remote-bundle-plan.md §7): a session through the remote door moves to the
    // home door once the network has listed its saved Mac, by Mac ID, for DiscoveryPolicy.moveAfter.
    // Main thread; all of it forgotten with the session (`resetHomeMove`).
    /// When the last move home started (DiscoveryPolicy.moveHome's `lastAttempt`).
    private var lastHomeMove: Double?
    /// Moves home in a row to one listing (its `savedSightings.since`) that did not complete.
    private var failedHomeMoves: (listing: Double, count: Int)?
    /// The rows that carry the saved Mac's tag, by row (DiscoveryPolicy.HomeRows): each one's tries,
    /// and those found not to be this session's Mac (another key at the pin, another launch, a kind 18
    /// not the Mac's, a goodbye), never dialed again while listed. A row's is forgotten once it is no
    /// longer listed (`moveHomeIfListed`).
    private var homeMoveRows = DiscoveryPolicy.HomeRows()
    /// The listing the move under way went to, and its row's Bonjour name (the session's afterwards).
    private var homeMoveListing: Double?
    private var homeMoveName: String?
    /// The home viewport the move sends first on its connection: this session's last, at this
    /// device's full rate (no cap away from home), taken as the move starts.
    private var homeMoveViewport: Viewport?
    /// How the move's connections speak to the home door: TLS `appshare/1` pinned to the saved Mac's key
    /// (DiscoveryPolicy.moveHomeTrust), the session's trust once it is home; and the row it went to,
    /// the session's row afterwards (a pin that fails later, docs/home-pairing-plan.md §7.6).
    private var homeMoveTrust: DiscoveryPolicy.HomeTrust?
    private var homeMoveRow: HomeRow?
    /// This remote session's verified kind 18s (StreamClient+Remote's `receiveMacInfo`: the newest
    /// `issuedAt`) and, while a move home is under way, the newest as it started, which the move's
    /// own kind 18, signed by the saved Mac's key, must reach (DiscoveryPolicy.HomeMoveInfo): a tag
    /// and a kind 18 captured before this session cannot take it over, and a kind 18 the Mac
    /// broadcasts during the move (read on the remote connection before the probe is judged) cannot
    /// refuse the Mac's own row (the adversarial review's race).
    var homeInfo = DiscoveryPolicy.HomeMoveInfo()
    /// The move home's next look (the listing's 2 s, the back-off).
    private var homeMoveCheck: DispatchWorkItem?
    #if DEBUG
    /// The listing whose "is on this network" line the console has printed.
    private var homeMoveAnnounced: Double?
    #endif
    /// How long a move's hand-over waits for the Mac to have read everything sent on the direct
    /// connection before what waits goes out anyway (SessionLink): past the worst direct round trip
    /// of Noah's sessions on 2026-09-24 (2.4 s), and no longer, since input waits meanwhile.
    private static let fenceTimeout = 3.0

    // Following the best path (DiscoveryPolicy.pathPlan, `followBestPath`). Main thread.
    /// What the network browser has shown of each Mac's paths: on a wired interface since when, on
    /// Wi-Fi now or moments ago.
    private var paths = DiscoveryPolicy.PathSightings()
    /// Each Mac's last network row that listed it on Wi-Fi, which a session that lost the cable dials
    /// while the browser lists no such row for a moment (DiscoveryPolicy.wifiFresh).
    private var lastWifiRow: [String: FoundMac] = [:]
    /// What iOS has said of the session connection's path since it became the session's.
    private var pathSignals = PathSignals()
    /// When the session connection last brought back a pong, or became the session's.
    private var lastPongAt = 0.0
    /// The session connection failed or closed, and a move carries the session on
    /// (DiscoveryPolicy's `reconnectNow`: over the cable again, or to Wi-Fi): the stream screen stays
    /// until the move takes over, and the session ends if it does not (`moveEnded`).
    private var sessionDead = false
    /// When this session's last move up (to the cable, or from AWDL, or a reconnect over the cable)
    /// and down (to Wi-Fi) started.
    private var lastMoveUp: Double?
    private var lastMoveDown: Double?
    /// The listing of the cable (its `paths.wiredSince`) the last move up went to; the one a move
    /// up found to reach another Mac, or another launch of Sill, which is not tried again while it
    /// lasts; and the moves up to one listing that did not complete, in a row, after which the next
    /// waits longer (DiscoveryPolicy.upWait).
    private var upListing: Double?
    private var refusedCable: Double?
    private var failedUps: (listing: Double, count: Int)?
    /// The plan's next look: the cable's 2 s, the hysteresis, the pong silence mark.
    private var pathCheck: DispatchWorkItem?
    /// After a move without a fence, what the session was watching: the Mac may have counted no
    /// device for a moment (the old connection closed before the new one came), and at zero devices
    /// it stops the stream (a staged window goes home). The new connection's first window list picks
    /// it again if nothing streams, the Desktop for a window that has gone. Nil otherwise.
    private enum MovedSource {
        case desktop
        case window(DiscoveryPolicy.ManualWindow)

        var streamSource: StreamSource {
            switch self {
            case .desktop: return .desktop
            case .window(let window): return .window(window.id)
            }
        }
    }
    private var resumeSource: (owner: NWConnection, source: MovedSource)?
    private var backgroundWindowToResume: (owner: NWConnection, previous: ReconnectSource)?
    /// The connection whose window list is reflected in `active` and `windows`. Main thread.
    private weak var sourceListOwner: NWConnection?
    private var sourceListRevision: UInt64 = 0
    private var sourceListReceipt: ViewerWindowListReceipt?
    private var queuedAutomaticSource: UUID?
    #if DEBUG
    /// The reason last printed as "path: kept: …", so that each prints once.
    private var lastKept: DiscoveryPolicy.Keep?
    #endif

    /// What iOS says of the session connection's path. `reported` is DiscoveryPolicy's
    /// `pathReported`: a path update that is not satisfied and names the Mac's address, the
    /// connection not viable, or back to waiting. `hinted` is `pathHinted`: an unsatisfied update
    /// that names only the service. A satisfied update naming the Mac's address, or the connection
    /// viable again, clears what it answers.
    private struct PathSignals {
        var unsatisfied = false
        var notViable = false
        var waiting = false
        var hinted = false
        var reported: Bool { unsatisfied || notViable || waiting }
    }
    #if DEBUG
    /// `-SillMoveTest` with `-SillConnect host:port`: rows the network browser did not list, so the
    /// move to the network runs against synthetic hosts, which no browser lists and which are not
    /// on AWDL (see `beginMoveTest`).
    private var testNetworkRows: [(name: String, endpoint: NWEndpoint)] = []
    /// `-SillMoveHomeTest`: the remote session's saved Mac as a network row, with its Mac ID (see
    /// `beginMoveHomeTest`).
    private var testHomeRows: [(name: String, endpoint: NWEndpoint, macID: String)] = []
    /// `-SillPathTest`: the session's Mac as a network row whose interfaces the test changes, and
    /// the addresses its "cable" and "Wi-Fi" are dialled at (see `beginPathTest`).
    private var pathTest: PathTest?
    #endif
    /// Macs this device last saw with Direct Wireless on, most recent first (DiscoveryPolicy.remember),
    /// keyed by the Bonjour name the connection was made to, the name both browsers list the Mac
    /// under. A discovery hint only: the panel never reads it, so a Mac's settings are still only ever
    /// the ones it sent on this connection. A launch argument seeds it for one run:
    /// -Sill.directWirelessMacs '("Mac mini")', or '()' to clear it.
    var directWirelessMacs = UserDefaults.standard.stringArray(forKey: StreamClient.directWirelessMacsKey) ?? []
    private static let directWirelessMacsKey = "Sill.directWirelessMacs"
    /// What the network browser has shown of each saved Mac, by Mac ID (DiscoveryPolicy.sightings,
    /// the rule `sightings` follows by Bonjour name; the ID outlasts a rename to "Mac mini (2)"): a
    /// lost saved Mac gets no remote dial within `networkGrace` of the moment its network row went,
    /// since a Mac the network listed moments ago is taken to be blinking, not gone
    /// (DiscoveryPolicy.remoteDialDue).
    var savedSightings = DiscoveryPolicy.NetworkSightings()
    #if DEBUG
    /// Harness connect cases: the discovery state is seeded, no browser ever runs, and Search Nearby
    /// or a row's tap only change what is shown.
    var mockDiscovery = false
    #endif

    // Sessions and reconnecting (main thread; StreamClient+Remote.swift).
    /// Why a remote dial was made: its failure copy and its retries depend on it.
    enum DialReason: Equatable { case tap, automatic, connectRemotely, afterPairing, launchArgument, connectionLink }

    /// The current connection's facts: set when it starts, cleared when it ends.
    struct Session {
        var route: SessionRoute
        /// The saved Mac it is with: its row's, its dial's, or learned from a verified kind 18.
        var macID: String?
        /// The Bonjour name it was made to (network and Direct rows).
        var bonjourName: String?
        /// Remote: the address that won, and why it was dialed.
        var candidate: RemoteDialPolicy.Candidate?
        var why: DialReason?
        /// At home: how its connections speak to the Mac's door (docs/home-pairing-plan.md §7.2),
        /// plain or TLS, and the key each is pinned to; nil for a remote session.
        var home: DiscoveryPolicy.HomeTrust? = nil
        /// The actual authenticated peer key of a remote dial's winner.
        var remotePin: Data? = nil
        /// The row it was dialed from, for a pin that fails (§7.6); nil for an address.
        var row: HomeRow? = nil
        /// The endpoint dialed (the DEBUG move and path tests start from it).
        var endpoint: NWEndpoint? = nil
        var embeddedPeerID: String? = nil
        var embeddedBridge: EmbeddedNetwork.Bridge? = nil
        var connectionLink: ConnectionLink.Target? = nil
        var dialPairing: SavedMacPairing? = nil
    }
    var session: Session? {
        didSet {
            recheckMacSignInTrust()
            recheckPairedSessionTrust()
        }
    }

    /// The row a session at home was dialed from.
    struct HomeRow: Equatable {
        /// FoundMac.id.
        let id: String
        /// Its TXT tag named the saved Mac; a row taken by its Bonjour name alone (a tap's or the
        /// automatic reconnect's) did not.
        let tagNamed: Bool
        /// Rows of that Mac whose pin already failed in this dial (§7.6).
        var tried: [String] = []
        /// A tap dialed it (not the automatic reconnect): a pin that fails there gets words.
        var tapped = false
    }

    struct ReconnectSource {
        let window: WindowInfo
        let pairing: MacTerminalSessionStore.Pairing
    }

    /// An automatic reconnect after a session ended on its own (docs/remote-access-plan.md §7.4).
    struct Reconnect {
        /// A saved Mac: its network row, its Direct row, then its saved addresses. Nil: today's
        /// rules, by exact Bonjour name.
        var macID: String?
        var bonjourName: String?
        /// What the status line calls the Mac.
        var name: String
        /// systemUptime of the loss, and this device's path then.
        var lostAt: Double
        var pathAtLoss: String
        /// False after goodbye `remoteOff` or `internetOff`: the rows only.
        var remoteAllowed: Bool
        var rememberedDirect: Bool
        var remoteFailures = 0
        var nextRemoteAt = 0.0
        /// The session ended with goodbye `quit`: a row listed since before `lostAt` is the Mac's
        /// registration that is going, left alone for DiscoveryPolicy.quitWait (`reconnectRow`).
        var afterQuit = false
        /// The listing of the Mac's row the reconnect dials (its `sightings.since`, `directSince` for a
        /// Direct row), the dials of it so far, none of which connected, and when the last started
        /// (DiscoveryPolicy.redialRow, issue #69). A listing seen afresh, and the app's return from
        /// the background, start again.
        var rowListing: Double?
        var rowDials = 0
        var lastRowDialAt: Double?
        var rowRetryJitter = 0.0
        /// An unsaved Mac on an open door (`p=0`): the key its lost session saw, which every dial of
        /// its row pins (DiscoveryPolicy.reconnectKey, reconnectTrust: the security scan's finding 3,
        /// 2026-10-29); another key ends the reconnect, and a tap takes any key. A plain door under the
        /// name is never dialed while it is set (a DEBUG build's; the review of #255). For a session
        /// that never saw one (a tap's dial that ended before its handshake), the key the last session
        /// under its name saw (`openKeys`; the review of #255). Nil for a saved Mac (pinned to its
        /// saved key), a plain door, and a session that never saw one under a name none saw one.
        var openKey: Data?
        var embeddedPeerID: String? = nil
        /// The reconnect after PiP ends in the background starts when the app returns.
        var waitsForForeground = false
        var backgroundSource: ReconnectSource? = nil
        var connectionLink: ConnectionLink.Target? = nil
        var dialPairing: SavedMacPairing? = nil
    }
    var reconnect: Reconnect?
    /// The key the last session at home under each Bonjour name saw on an open door (`p=0`), in
    /// memory: DiscoveryPolicy.reconnectKey's `earlier`. A tap clears the reconnect and dials any
    /// key, so a tap whose dial ended before its handshake (one the reconnect's own words invite
    /// while the Mac is away) left a reconnect that took any key under that name, the pin of the
    /// session before it lost (the review of #255, 2026-10-29); that reconnect pins this key instead.
    /// Set as a session's first connection is ready. Main thread.
    var openKeys: [String: Data] = [:]
    /// The reconnect's retry timer chain now running (`scheduleReconnectRetry`).
    private var reconnectRetryChain = 0
    /// The dial in flight, remote or pairing: one at a time each.
    var remoteDial: RemoteConnector?
    var pairingDial: RemoteConnector?
    var embeddedPairingID: String?
    /// The next look at the reconnect (a Direct row's `directWait` and `networkGrace`, a remote
    /// dial's due time, the end of `redialWindow`).
    var reconnectCheck: DispatchWorkItem?
    /// A remote session's first window list must come within 10 s of `.ready`.
    var firstListDeadline: DispatchWorkItem?
    /// A kind 22 on the current connection: why the Mac is about to close it, and what to do then
    /// (GoodbyePolicy). One that does not decode reads as reason "", a reason this build does not know.
    var goodbye: Goodbye?
    /// The Mac's own words from the goodbye that ended the last session, when it was a notice
    /// ("update", or a reason this build does not know): the connect screen's status line
    /// (GoodbyePolicy), and for "update" the App Store link under it, shown while the status line
    /// still says it: the next status (a tap, a dial, Forget) takes the link away. Cleared by the
    /// next session's tear-down.
    struct Notice: Equatable {
        let text: String
        var storeLink = false
    }
    @Published var notice: Notice?
    /// The Mac's version and protocol from this session's window lists (`WindowList.hostVersion`,
    /// `protocol`): nil from SillHost and from Macs before 2026-09-25. Shown nowhere yet; kept so a
    /// later device can tell a Mac from the first public build from what it needs (§14). Cleared
    /// with the session.
    @Published var hostVersion: String?
    @Published var hostProtocol: Int?
    @Published private(set) var viewerModeState: ViewerModeState?
    @Published private(set) var hasNegotiatedViewerModes = false
    @Published private(set) var viewerModePicked: ViewerMode?
    @Published private(set) var viewerModePending: ViewerMode?
    @Published private(set) var viewerModeNotice: String?
    @Published private var presentedMirrorInputPicture: ViewerModeState.MirrorInputPicture?
    @Published private(set) var mirrorFieldFocus: ScopedFieldFocus?
    /// The person's latest Mirror release this connection sent tagged (`ScopedFieldTap.taggedMirrorRelease`), with the
    /// grant and picture it went to. Nil before one, after an untagged release, a new picture or connection, and once the
    /// person puts the keyboard away (`forgetMirrorTap`).
    private var mirrorLatestTap: (token: String, scope: String, picture: ViewerModeState.MirrorInputPicture)?
    private var viewerModeRequest: ViewerModeRequest?
    private var viewerModeAttempt: UUID?
    private var viewerModeNeedsTerminal = false
    private enum MirrorControlRetirement {
        case needed
        case sent(String)
    }
    private var mirrorControlRetirement: MirrorControlRetirement?
    private var automaticMirrorControlAttemptedDisplay: String?

    var canOpenViewerTerminal: Bool {
        !hasNegotiatedViewerModes || (viewerModePicked == .terminal && viewerModeState?.active == .terminal)
    }

    func selectViewerMode(_ mode: ViewerMode) {
        requestViewerMode(mode)
    }

    var viewerMirror: ViewerMirrorState? {
        viewerModePicked == .mirror ? hostActiveMirror : nil
    }

    private var hostActiveMirror: ViewerMirrorState? {
        guard viewerModeState?.active == .mirror,
              let mirror = viewerModeState?.mirror, mirror.valid else { return nil }
        return mirror
    }

    var mirrorInputScope: String? {
        guard let scope = mirrorControlScope, let picture = viewerModeState?.mirrorInputPicture,
              presentedMirrorInputPicture == picture else { return nil }
        return scope
    }

    private var mirrorControlScope: String? {
        guard connected, pairedMacIsCurrent, viewerModePending == nil, active == .desktop,
              mirrorSceneActive, lockWhy == nil, lockShade == nil,
              mirrorControlRetirement == nil,
              let picture = viewerModeState?.mirrorPictureScope, scopedPictureScope == picture,
              displayView.acceptsNewPointer else { return nil }
        return viewerMirror?.controlScope
    }

    func selectMirrorDisplay(_ display: String) {
        guard let mirror = viewerMirror, mirror.displays.contains(where: { $0.id == display }) else { return }
        requestViewerMode(.mirror, display: display, control: mirror.automaticControl == true ? nil : false)
    }

    @discardableResult
    func selectMirrorWorkspace(display: String, space: String, revision: String) -> Bool {
        guard let mirror = viewerMirror, let scope = mirrorInputScope,
              mirror.displays.contains(where: { $0.id == display }) else { return false }
        if let topology = mirror.workspaces, topology.valid {
            guard topology.revision == revision,
                  topology.displays.contains(where: { $0.display == display && $0.ids.contains(space) }),
                  !(display == mirror.display && topology.displays.first(where: { $0.display == display })?.current == space)
            else { return false }
            let gesture = TrackpadGesture(gesture: TrackpadGesture.selectWorkspace, space: space,
                                          spaceRevision: revision, workspaceDisplay: display)
            retireVisibleMirrorFieldFocus()
            return sendViewerMirrorGesture(gesture, scope: scope)
        }
        guard display == mirror.display, let spaces = mirror.spaces, spaces.valid,
              spaces.revision == revision, spaces.ids.contains(space), spaces.current != space else { return false }
        retireVisibleMirrorFieldFocus()
        return sendViewerMirrorGesture(TrackpadGesture(gesture: TrackpadGesture.selectSpace, space: space,
                                                       spaceRevision: revision), scope: scope)
    }

    func changeViewerMirror(display: String, control: Bool) {
        guard let mirror = viewerMirror, mirror.displays.contains(where: { $0.id == display }),
              !control || mirror.canControl else { return }
        requestViewerMode(.mirror, display: display, control: control)
    }

    func sendViewerMirrorInput(_ event: InputEvent, scope: String) {
        guard mirrorInputScope == scope else { return }
        if TextInputRules.movesCaret(event) { onCaretMayMove?() }
        guard case .pointer(.leftUp, _, _, _) = event, mirrorEchoesTaps else {
            _ = sendViewerMirrorMessage(.input, payload: Wire.encode(event), scope: scope)
            return
        }
        // Each release is the person's newest tap: only the text hint echoing it may open the keyboard.
        mirrorLatestTap = nil
        let token = UUID().uuidString.lowercased()
        guard let tagged = ScopedFieldTap.taggedMirrorRelease(event, fieldTap: token, scope: scope) else {
            _ = sendViewerMirrorMessage(.input, payload: Wire.encode(event), scope: scope)
            return
        }
        if sendViewerMirrorMessage(.input, payload: tagged, scope: scope),
           let picture = viewerModeState?.mirrorInputPicture {
            mirrorLatestTap = (token, scope, picture)
        }
    }

    /// The Mac echoes the token of a tagged Mirror release in the text hint that answers it (`ViewerMirrorState.fieldTap`).
    private var mirrorEchoesTaps: Bool { viewerMirror?.fieldTap == ScopedFieldTap.mirrorGeneration }

    /// Whether a current Mirror text hint may open the keyboard by itself. A Mac that echoes taps: only the hint that
    /// answers the person's latest release, on its grant and picture, while they have not put the keyboard away since.
    /// An older Mac: the view's own rule decides (ContentView's `mirrorKeyboardPutAway`).
    func mirrorHintAnswersLatestTap(_ hint: ScopedFieldFocus) -> Bool {
        guard mirrorEchoesTaps else { return true }
        guard let tap = mirrorLatestTap, let echo = hint.fieldTap else { return false }
        return echo == tap.token && hint.scope == tap.scope && mirrorInputScope == tap.scope
            && viewerModeState?.mirrorInputPicture == tap.picture
    }

    /// The person put the Mirror keyboard away: no answer to a tap from before opens it again.
    func forgetMirrorTap() { mirrorLatestTap = nil }

    @discardableResult
    func sendViewerMirrorGesture(_ gesture: TrackpadGesture, scope: String) -> Bool {
        sendViewerMirrorMessage(.gesture, payload: Wire.encode(gesture), scope: scope)
    }

    func dismissMirrorOverview() {
        guard viewerMirror?.inputPaused == true, let scope = mirrorControlScope else { return }
        let gesture = TrackpadGesture(gesture: TrackpadGesture.closeSpaceOverview)
        _ = sendViewerMirrorMessage(.gesture, payload: Wire.encode(gesture), scope: scope, dismissingOverview: true)
    }

    func canFocusMirrorWindow(_ choice: WindowPickerState.Choice) -> Bool {
        guard let picker = windowPicker, picker.mirrorFocus == WindowPickerState.mirrorFocusVersion,
              picker.state == .ready, picker.offer != nil, mirrorInputScope != nil,
              choice.kind == WindowPickerState.Choice.windowKind, choice.mirrorFocusable == true else { return false }
        return picker.choices?.contains(choice) == true
    }

    @discardableResult
    func focusMirrorWindow(_ choice: WindowPickerState.Choice) -> Bool {
        guard viewerMirror != nil else { return false }
        guard mirrorInputScope != nil else {
            viewerModeNotice = viewerMirror?.controlScope != nil ? "Control is still connecting." : "Start Control to open a window."
            return false
        }
        guard canFocusMirrorWindow(choice), let offer = windowPicker?.offer,
              let scope = mirrorInputScope else {
            viewerModeNotice = "That window is no longer available."
            return false
        }
        onCaretMayMove?()
        let gesture = TrackpadGesture(gesture: TrackpadGesture.focusMirrorWindow,
                                      pickerOffer: offer, pickerChoice: choice.id)
        guard sendViewerMirrorGesture(gesture, scope: scope) else {
            viewerModeNotice = "The window couldn’t be opened on this connection."
            return false
        }
        retireVisibleMirrorFieldFocus()
        if viewerModeState?.note == nil { viewerModeNotice = nil }
        return true
    }

    private func retireVisibleMirrorFieldFocus() {
        guard let hint = mirrorFieldFocus, hint.state != .none else { return }
        // Keep the receiver's sequence watermark while dismissing the old editor hint.
        mirrorFieldFocus = ScopedFieldFocus(scope: hint.scope, seq: hint.seq, state: .none)
    }

    private func sendViewerMirrorMessage(_ kind: StreamMessageKind, payload: Data, scope: String,
                                         dismissingOverview: Bool = false) -> Bool {
        guard (dismissingOverview ? mirrorControlScope : mirrorInputScope) == scope, let connection else { return false }
        let packet = ScopedWindowSwitch.encode(payload, scope: scope)
        guard !packet.isEmpty else { return false }
        let message = StreamMessage(kind: kind, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: packet)
        return sessionLink.sendOnCurrent(message.serialized(), connection: connection)
    }

    private var mirrorSceneActive: Bool {
        recordedViewerSceneActive && sceneInFront && !appInBackground
    }

    private func reconcileMirrorControl() {
        let mirror = viewerMirror
        // A grant can arrive after the scene has already left the foreground.
        if !mirrorSceneActive, mirrorControlRetirement == nil,
           mirror?.controlScope != nil || viewerModePending == .mirror {
            mirrorControlRetirement = .needed
        }
        if mirrorControlRetirement != nil {
            guard viewerModePending == nil else { return }
            if let mirror = hostActiveMirror, mirror.controlScope != nil, let state = viewerModeState {
                retireMirrorControl(display: mirror.display, generation: state.generation)
                return
            }
            mirrorControlRetirement = nil
        }
        guard connected, pairedMacIsCurrent, mirrorSceneActive, active == .desktop,
              lockWhy == nil, lockShade == nil,
              !switchingWindow, viewerModePending == nil,
              let mirror, mirror.automaticControl == true, mirror.canControl, mirror.controlScope == nil,
              let picture = viewerModeState?.mirrorPictureScope, scopedPictureScope == picture,
              automaticMirrorControlAttemptedDisplay != mirror.display else { return }
        automaticMirrorControlAttemptedDisplay = mirror.display
        changeViewerMirror(display: mirror.display, control: true)
    }

    private func retireMirrorControl(display: String, generation: String) {
        guard let connection else { return }
        if case .sent(let previous) = mirrorControlRetirement, previous == generation { return }
        let request = ViewerModeRequest(generation: generation, mode: .mirror, display: display, control: false)
        let message = StreamMessage(kind: .viewerMode, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(request))
        if sessionLink.sendOnCurrent(message.serialized(), connection: connection) {
            mirrorControlRetirement = .sent(generation)
        }
    }

    private func requestViewerMode(_ mode: ViewerMode, display: String? = nil, control: Bool? = nil) {
        guard connected, sceneInFront, !appInBackground, lockWhy == nil, lockShade == nil,
              mode != .mirror || mirrorSceneActive,
              !switchingWindow, let connection, let state = viewerModeState, viewerModePending == nil else { return }
        viewerModeNotice = nil
        guard pairedMacIsCurrent, state.offered.contains(mode),
              WindowPickerMessage.isLowercaseUUID(state.generation) else { return }
        if state.active == mode, display == nil, control == nil {
            if mode != .terminal, macTerminal != nil { closeMacTerminal() }
            viewerModePicked = mode
            if mode == .terminal { openMacTerminal() }
            reconcileMirrorControl()
            return
        }
        let request = ViewerModeRequest(generation: state.generation, mode: mode, display: display, control: control)
        let message = StreamMessage(kind: .viewerMode, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(request))
        guard sessionLink.sendOnCurrent(message.serialized(), connection: connection) else {
            viewerModeNotice = "The connection ended."
            return
        }
        let attempt = UUID()
        viewerModeAttempt = attempt
        viewerModeRequest = request
        // A timeout can restore the same picture. Its earlier taps belonged to the previous control interval.
        forgetMirrorTap()
        viewerModePending = mode
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection,
                  self.viewerModePending == mode, self.viewerModeAttempt == attempt else { return }
            self.viewerModePending = nil
            self.viewerModeRequest = nil
            self.viewerModeNotice = "The Mac has not completed the mode change."
            self.reconcileMirrorControl()
        }
    }

    private func applyViewerMode(_ offered: ViewerModeState?, paired: Bool, locked: Bool) {
        let next = paired ? offered.flatMap { WindowPickerMessage.isLowercaseUUID($0.generation) ? $0 : nil } : nil
        let previousNote = viewerModeState?.note
        if next != nil, !hasNegotiatedViewerModes { hasNegotiatedViewerModes = true }
        if viewerModeState?.mirrorInputPicture != next?.mirrorInputPicture || locked {
            presentedMirrorInputPicture = nil
            mirrorLatestTap = nil
            if let hint = mirrorFieldFocus, hint.scope == next?.mirror?.controlScope {
                retireVisibleMirrorFieldFocus()
            } else {
                mirrorFieldFocus = nil
            }
        }
        if viewerModeState != next { viewerModeState = next }
        if next?.active != .mirror || next?.mirror?.canControl != true || next?.mirror?.controlScope != nil {
            automaticMirrorControlAttemptedDisplay = nil
        }
        if hasNegotiatedViewerModes, !canOpenViewerTerminal, macTerminal != nil { closeMacTerminal() }
        if locked {
            viewerModePending = nil
            viewerModeRequest = nil
            viewerModeNeedsTerminal = false
            mirrorControlRetirement = nil
            return
        }
        guard let next else { return }
        if let request = viewerModeRequest, next.generation != request.generation {
            let matchesDisplay = request.display.map { next.mirror?.display == $0 } ?? true
            let matchesControl = request.control.map { (next.mirror?.controlScope != nil) == $0 } ?? true
            if next.active == request.mode, matchesDisplay, matchesControl {
                viewerModePending = nil
                viewerModeRequest = nil
                viewerModePicked = request.mode
                viewerModeNeedsTerminal = request.mode == .terminal
            } else if let note = next.note {
                viewerModePending = nil
                viewerModeRequest = nil
                viewerModeNotice = SafeText.label(note, limit: WindowPickerState.maxNote)
            }
        } else if viewerModeRequest == nil, viewerModePicked == .mirror, next.note != previousNote {
            viewerModeNotice = next.note.map { SafeText.label($0, limit: WindowPickerState.maxNote) }
        }
        if viewerModeNeedsTerminal && next.active == .terminal && macTerminalOffered {
            openMacTerminal()
            if macTerminal != nil { viewerModeNeedsTerminal = false }
        }
        reconcileMirrorControl()
    }

    @Published var hostScopedWindow = false {
        didSet {
        if hostScopedWindow { endBackgroundGrace() }
        if !hostScopedWindow { unlockDialog = nil }
        if hostScopedWindow != oldValue { PictureInPictureHub.shared.update() }
        }
    }
    @Published private(set) var scopedWindowSwitch: String? {
        didSet {
            if scopedWindowSwitch != oldValue {
                invalidateQuitSharedApp()
                sessionInputNotice = nil
                unlockDialog = nil
                scopedThumbnails.removeAll()
                soundCheckRequest = nil
                soundCheckAppAudio = nil
                soundCheckMicrophone = nil
            }
        }
    }
    @Published private var sessionCheckOffered = false
    @Published var sessionInputNotice: String?
    @Published private var soundCheckAppAudio: String?
    @Published private var soundCheckMicrophone: String?
    private var soundCheckRequest: String?
    private var inputNoticeRevision = 0

    var canCheckSessionSound: Bool {
        sessionCheckOffered && scopedWindowSwitch != nil && scopedTourPicture != nil
    }

    var soundCheckResult: String? {
        guard canCheckSessionSound, let appAudio = soundCheckAppAudio, let microphone = soundCheckMicrophone else { return nil }
        return [appAudio, microphone].joined(separator: "\n")
    }

    func checkSessionSound() {
        guard canCheckSessionSound, let owner = connection, let scope = scopedWindowSwitch else { return }
        let request = UUID().uuidString.lowercased()
        soundCheckRequest = request
        soundCheckAppAudio = nil
        soundCheckMicrophone = nil
        if scopedAudioPlaying, !soundMuted {
            sound.recentScopedAudio(owner: ObjectIdentifier(owner), scope: scope) { [weak self] received in
                DispatchQueue.main.async {
                    guard let self, self.soundCheckRequest == request, self.canCheckSessionSound else { return }
                    self.soundCheckAppAudio = switch received {
                    case .some(true): "Recent shared app audio reached this device."
                    case .some(false): "No recent app audio reached this device. Play sound in the shared app and check again."
                    case nil: "Shared app audio is off or still connecting."
                    }
                }
            }
        } else {
            soundCheckAppAudio = "Shared app audio is off on this device."
        }
        send(.sessionCheck, payload: Wire.encode(SessionCheck(scope: scope, code: .checkMic, request: request)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.soundCheckRequest == request, self.canCheckSessionSound,
                  self.soundCheckMicrophone == nil else { return }
            self.soundCheckMicrophone = "The Mac didn’t answer the microphone check. Try again."
        }
    }

    @Published private(set) var scopedPictureScope: String?
    var scopedTourPicture: ScopedTourPicture? {
        guard hostScopedWindow, connected, sceneInFront, !appInBackground, pairedMacIsCurrent,
              goodbye == nil, lockWhy == nil, lockShade == nil, !lockView, macSignIn == nil,
              !switchingWindow, pendingScopedSwitch == nil, let connection, connection.state == .ready,
              case .window(let id) = active, windows.contains(where: { $0.id == id }) else { return nil }
        return ScopedTourPicture(owner: ObjectIdentifier(connection), window: id, grantedScope: scopedWindowSwitch,
                                 pictureScope: scopedPictureScope)
    }

    @Published private(set) var scopedFrameRate: ScopedFrameRate?
    private weak var scopedFrameRateConnection: NWConnection?

    var scopedFrameRateOffer: ScopedFrameRate? {
        guard connected, sceneInFront, !appInBackground, pairedMacIsCurrent, goodbye == nil,
              hostScopedWindow, lockWhy == nil, lockShade == nil, macSignIn == nil,
              macTerminal == nil, !switchingWindow, pendingScopedSwitch == nil,
              case .window = active, let owner = scopedFrameRateConnection,
              connection === owner, owner.state == .ready,
              let offer = scopedFrameRate, offer.scope == scopedWindowSwitch,
              lastViewport != nil else { return nil }
        return offer
    }

    func setFullFrameRate(_ full: Bool, offered: ScopedFrameRate, on owner: NWConnection?) {
        guard let owner, owner === connection, scopedFrameRateConnection === owner,
              scopedFrameRateOffer == offered, var viewport = lastViewport else { return }
        viewport.scopedFrameRate = ScopedFrameRate(scope: offered.scope, full: full)
        let message = StreamMessage(kind: .viewport, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(viewport))
        _ = sessionLink.sendOnCurrent(message.serialized(), connection: owner)
    }

    func clearScopedFrameRate() {
        if scopedFrameRate != nil { scopedFrameRate = nil }
        scopedFrameRateConnection = nil
    }
    @Published private(set) var scopedFieldFocusOffered = false
    @Published private(set) var scopedFieldFocus: ScopedFieldFocus?

    var scopedSecureFocused: Bool { scopedFieldFocus?.state == .secure }

    var scopedFieldFocusReady: Bool {
        scopedFieldFocusOffered && scopedFieldFocus != nil
            && scopedFieldFocus?.scope == scopedPictureScope && connected && !switchingWindow
            && pendingScopedSwitch == nil && lockWhy == nil && lockShade == nil
            && (scopedSecureFocused || (inlineFieldTarget == nil && scopedFieldTarget == nil))
    }

    /// Identifies the current live connection, share, and active input grant, or nil when
    /// disconnected, backgrounded, locked, switching windows, paused, or showing no source.
    /// Used to fence delayed IME callbacks (`SoftNewlines`) so nothing fires across focus,
    /// connection, grant, or share boundaries.
    var liveInputGrantToken: String? {
        guard connected, sceneInFront, lockWhy == nil, lockShade == nil,
              !switchingWindow, pendingScopedSwitch == nil, !inputPaused, !inputModalBlocked,
              macTerminal == nil, fileReceiver.export == nil, active != .none,
              let connection, let startedAt = connectedAt else { return nil }
        let scope = scopedWindowSwitch ?? ""
        return "\(ObjectIdentifier(connection))|\(startedAt.timeIntervalSinceReferenceDate)|\(active)|\(scope)|\(inputGrantRevision)"
    }
    /// Connection, session, window and switch scope. The approved slider reads this as `pressRoute.scope`.
    private struct SliderInputRoute { let scope: String }
    private var pressRoute: SliderInputRoute? {
        guard let connection, let startedAt = connectedAt else { return nil }
        let scope = "\(ObjectIdentifier(connection))|\(startedAt.timeIntervalSinceReferenceDate)|\(active)|\(scopedWindowSwitch ?? "")"
        return SliderInputRoute(scope: scope)
    }

    /// The open native adjustment of a Mac slider in App Windows (kind 219), for StreamScreen's card. Main thread.
    @Published private(set) var scopedSlider: ScopedSliderModel.Adjustment?
    private var sliderModel = ScopedSliderModel()
    /// The list's `fieldTapScope` while it offers tagged releases (`ScopedSliderModel.tapScope`), and whether it makes
    /// kind 219 live for it.
    private var scopedTapScope: String?
    private var scopedSliderLive = false
    private var sliderLiveScope: String? { scopedSliderLive ? scopedTapScope : nil }
    /// A slider may open, take a set or apply a result only while its picture is in front and takes input.
    private var sliderTakesInput: Bool {
        sceneInFront && !appInBackground && lockWhy == nil && lockShade == nil && !switchingWindow
            && pendingScopedSwitch == nil && !inputPaused && hostScopedWindow
    }

    /// A left release on a shared app window, tagged with a fresh token while the list offers `fieldTapScope`
    /// (`ScopedFieldTap`, the same tag a Mirror release carries); the host may answer it with a slider's `open`. Nil:
    /// it goes untagged.
    private func tagScopedRelease(_ event: InputEvent) -> Data? {
        guard hostScopedWindow, case .pointer(.leftUp, _, _, _) = event, let scope = scopedTapScope,
              let route = pressRoute?.scope else { return nil }
        let token = UUID().uuidString.lowercased()
        guard let tagged = ScopedFieldTap.taggedMirrorRelease(event, fieldTap: token, scope: scope) else { return nil }
        sliderModel.tapped(token: token, scope: scope, route: route)
        publishScopedSlider()
        return tagged
    }

    private func applyScopedSliderList(_ list: WindowList, paired: Bool) {
        scopedTapScope = ScopedSliderModel.tapScope(in: list, paired: paired)
        scopedSliderLive = ScopedSliderModel.offersSlider(in: list, paired: paired)
        sliderModel.keep(liveScope: sliderLiveScope, route: pressRoute?.scope)
        publishScopedSlider()
    }

    private func receiveScopedSlider(_ message: ScopedSlider) {
        switch message.op {
        case .open:
            guard sliderTakesInput else { return }
            _ = sliderModel.open(message, liveScope: sliderLiveScope, route: pressRoute?.scope)
        case .result:
            _ = sliderModel.result(message)
        case .set:
            return
        }
        publishScopedSlider()
    }

    /// The person let go of the slider at `value`: one `set` on the open adjustment's scope and route, when the value
    /// differs from what the Mac holds or was last asked for. True when it went out; a set the link would not take (a
    /// held connection) is not left awaiting a result (`ScopedSliderModel.set`).
    @discardableResult
    func setScopedSlider(_ value: Double) -> Bool {
        guard sliderTakesInput, let owner = connection else { return false }
        let link = sessionLink
        let sent = sliderModel.set(value, liveScope: sliderLiveScope, route: pressRoute?.scope,
                                   edit: UUID().uuidString.lowercased()) { set in
            let message = StreamMessage(kind: .scopedSlider, timestamp: Date().timeIntervalSince1970,
                                        isKeyframe: false, payload: set.encoded)
            return link.sendOnCurrent(message.serialized(), connection: owner)
        }
        publishScopedSlider()
        return sent != nil
    }

    /// The Mac unlock card for this App Windows share (kind 221). Nil hides it. Main thread.
    @Published private(set) var unlockDialog: UnlockDialog?

    func receiveUnlockDialog(_ message: UnlockDialog) {
        guard hostScopedWindow, lockWhy == nil, message.scope == scopedWindowSwitch else {
            unlockDialog = nil
            return
        }
        switch message.op {
        case .hide:
            unlockDialog = nil
        case .show:
            unlockDialog = message
        case .press:
            break
        }
    }

    func pressUnlockDialog(_ button: UnlockDialog.Button) {
        guard sceneInFront, !appInBackground, lockWhy == nil, let dialog = unlockDialog, dialog.op == .show,
              let target = dialog.target, let owner = connection else { return }
        let request = UnlockDialog.press(scope: dialog.scope, target: target, button: button)
        guard request.isValid else { return }
        let message = StreamMessage(kind: .unlockDialog, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: request.encoded)
        queue.async { [weak self] in
            guard let self, self.connection === owner else { return }
            _ = self.link.sendOnCurrent(message.serialized(), connection: owner)
        }
    }

    /// Keystrokes for the password field the Mac card already has. The text is not kept here.
    func sendUnlockDialogInput(_ event: InputEvent) {
        guard sceneInFront, !appInBackground, lockWhy == nil, let dialog = unlockDialog, dialog.passwordField == true,
              let target = dialog.target, let grant = liveInputGrantToken, let owner = connection,
              let payload = dialog.encodeInput(event) else { return }
        let scope = dialog.scope
        queue.async { [weak self] in
            guard let self, self.connection === owner else { return }
            self.flushPendingMove()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.connection === owner, self.liveInputGrantToken == grant,
                      self.unlockDialog?.target == target, self.unlockDialog?.scope == scope,
                      self.unlockDialog?.passwordField == true else { return }
                let message = StreamMessage(kind: .input, timestamp: Date().timeIntervalSince1970,
                                            isKeyframe: false, payload: payload)
                _ = self.link.sendOnCurrent(message.serialized(), connection: owner)
            }
        }
    }

    /// The person closed the slider: nothing more is sent, and a late result changes nothing.
    func dismissScopedSlider() {
        sliderModel.end()
        publishScopedSlider()
    }

    private func endScopedSlider(tapScope: String?, live: Bool) {
        sliderModel.end()
        scopedTapScope = tapScope
        scopedSliderLive = live
        publishScopedSlider()
    }

    private func publishScopedSlider() {
        if scopedSlider != sliderModel.adjustment { scopedSlider = sliderModel.adjustment }
    }

    private var incomingPictureScope: String?
    private var listedPictureScope: String?
    private var incomingMirrorInputPicture: ViewerModeState.MirrorInputPicture?
    private var listedMirrorInputPicture: ViewerModeState.MirrorInputPicture?
    private var pendingRememberWindowID: UInt32?

    @Published private var pendingScopedSwitch: (request: UUID, target: UInt32)? {
        didSet { if pendingScopedSwitch != nil { invalidateQuitSharedApp() } }
    }

    func clearPendingScopedSwitch() {
        pendingScopedSwitch = nil
    }

    var scopedWindowTabs: ScopedWindowTabs {
        ScopedWindowTabs(windows: windows, active: active,
                         available: hostScopedWindow && scopedWindowSwitch != nil && lockWhy == nil)
    }

    var canSwitchScopedWindow: Bool {
        sceneInFront && !switchingWindow && pendingScopedSwitch == nil && scopedWindowTabs.tabs.count > 1
    }

    #if DEBUG
    func showMockScopedThumbnails(_ previews: [UInt32: UIImage]) {
        guard mockDiscovery else { return }
        scopedWindowSwitch = UUID().uuidString.lowercased()
        windowPicker = WindowPickerState(state: .available)
        // Leave some titles without a picture to exercise the unapproved/pending fallback.
        scopedThumbnails = previews.filter { $0.key != 104 }
    }
    #endif

    func setSiblingWindowPreviews(_ enabled: Bool) {
        guard siblingWindowPreviews != nil, sceneInFront, !appInBackground, lockWhy == nil,
              !switchingWindow, let scope = scopedWindowSwitch else { return }
        sendAfterInput(.sessionThumbnailPreference,
                       Wire.encode(SessionThumbnailPreference(scope: scope, enabled: enabled)))
    }

    func selectScopedWindow(_ id: UInt32) {
        #if DEBUG
        if mockDiscovery, canSwitchScopedWindow, windows.contains(where: { $0.id == id }) {
            active = .window(id)
            return
        }
        #endif
        guard canSwitchScopedWindow, let scope = scopedWindowSwitch, active != .window(id),
              windows.contains(where: { $0.id == id }) else { return }
        let payload = ScopedWindowSwitch.encode(Wire.encode(StreamSource.window(id)), scope: scope)
        let request = UUID()
        pendingScopedSwitch = (request, id)
        sendAfterInput(.selectSource, payload)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.pendingScopedSwitch?.request == request else { return }
            self.pendingScopedSwitch = nil
        }
    }

    @Published private(set) var windowPicker: WindowPickerState? {
        didSet { if windowPicker == nil { clearWindowPickerPages() } }
    }
    @Published private(set) var pickerPreviews: [String: UIImage] = [:]
    private var pickerPreviewOffer: String?
    private var pickerPreviewRequested = false
    private var pickerMirrorPictureScope: String?
    private weak var pickerMirrorConnection: NWConnection?
    private var mirrorPreviewRequest: (id: UUID, connection: NWConnection, picture: String, task: Task<Bool, Never>)?
    private var pickerPreviewChoices: Set<String>?
    @Published var windowPickerProblem: String?
    @Published private var windowSelection: WindowSelection? {
        didSet { if oldValue == nil, windowSelection != nil { invalidateQuitSharedApp() } }
    }
    private var pickerOpen = false
    private var pickerWantsInstalledApps = false
    private var pickerPages: WindowPickerPages?
    private var pickerDeniedUntil: ContinuousClock.Instant?
    private var pickerLastRequest: [Bool: ContinuousClock.Instant] = [:]
    private var pickerQuery = ""
    private var pickerSearchRequest: (offer: String, query: String)?
    private var pickerRequestID: UUID?
    private var pickerPendingReply: (id: UUID, connection: NWConnection, host: String?, picture: String?,
                                     installed: Bool, deadline: ContinuousClock.Instant)?
    private var pickerReplyTimeout: DispatchWorkItem?

    var showsInlineAppPicker: Bool {
        connected && hostScopedWindow && active == .none && lockWhy == nil && lockShade == nil
            && (!hasNegotiatedViewerModes || viewerModeState?.active == .windows)
            && !switchingWindow && windowPicker?.allApps == WindowPickerState.allAppsVersion
    }

    private struct WindowPickerPages {
        let offer: String
        let count: Int
        var next = 0
        var choices: [WindowPickerState.Choice] = []
        var ids: Set<String> = []
    }

    private struct WindowSelection {
        // Both the host's pick and Galaxy's handoff expire after 20 seconds.
        static let lifetime: TimeInterval = 20
        let token = UUID()
        let deadline = DispatchTime.now() + lifetime
        let source: StreamSource
        let launchID: String?
        let macID: String?
        let pin: Data?
        var dialPairing: SavedMacPairing? = nil
        var handoffRoute: WindowHandoffRoute?
        var reconnecting: Bool { handoffRoute != nil }
    }

    private enum WindowHandoffRoute {
        case embedded(String)
        case remote(RemoteDialPolicy.Candidate)
        case link(ConnectionLink.Target)
        case home(NWEndpoint, name: String, peerToPeer: Bool)
    }

    var switchingWindow: Bool { windowSelection != nil }
    var suggestedWindowPickerBundleID: String? {
        guard connected, hostScopedWindow, lockWhy == nil else { return nil }
        let paired = session.map { $0.route.isRemote ? $0.macID != nil : Self.isPaired($0.home) } ?? false
        return SavedMacs.suggestedBundleID(for: session?.macID, paired: paired, in: savedMacs)
    }

    var canSuggestWindowPickerReopen: Bool {
        guard connected, hostScopedWindow, lockWhy == nil,
              windowPicker?.reopenLast == WindowPickerState.reopenLastVersion else { return false }
        let paired = session.map { $0.route.isRemote ? $0.macID != nil : Self.isPaired($0.home) } ?? false
        guard paired, let macID = session?.macID, let mac = savedMac(macID),
              mac.fingerprintData != nil, mac.revoked != true, mac.newKey != true else { return false }
        return true
    }

    private var favoritePickerMacID: String? {
        guard connected, hostScopedWindow, lockWhy == nil, !switchingWindow,
              let session, let macID = session.macID, let mac = savedMac(macID),
              mac.fingerprintData != nil, mac.revoked != true, mac.newKey != true,
              session.route.isRemote || Self.isPaired(session.home) else { return nil }
        return macID
    }

    var canFavoriteSharedApps: Bool { favoritePickerMacID != nil }

    var favoriteSharedApps: Set<String> {
        guard let macID = favoritePickerMacID else { return [] }
        return SavedMacs.favorites(for: macID, in: savedMacs)
    }

    func toggleFavoriteSharedApp(_ bundleID: String, offer: String) {
        guard let macID = favoritePickerMacID, let picker = windowPicker,
              picker.state == .ready, picker.offer == offer,
              picker.choices?.contains(where: { $0.bundleID == bundleID }) == true,
              let updated = SavedMacs.togglingFavoriteApp(bundleID, for: macID, in: savedMacs) else { return }
        savedMacs = updated
        storeSavedMacs()
    }

    private func rememberSharedApp(windowID: UInt32, paired: Bool) {
        guard connected, hostScopedWindow, lockWhy == nil, !switchingWindow, active == .window(windowID),
              let window = windows.first(where: { $0.id == windowID }),
              let updated = SavedMacs.notingSharedApp(window.bundleID, for: session?.macID,
                                                      paired: paired, in: savedMacs) else { return }
        savedMacs = updated
        storeSavedMacs()
    }
    var reconnectingWindow: Bool { windowSelection?.reconnecting == true }
    var windowSelectionMacID: String? { windowSelection?.macID }
    var windowHandoffUsesEmbeddedRoute: Bool {
        if case .embedded? = windowSelection?.handoffRoute { return true }
        return false
    }

    @MainActor
    func requestMirrorWindowPreviews() async -> Bool {
        guard viewerModePicked == .mirror, viewerModeState?.active == .mirror, sceneInFront,
              lockWhy == nil, lockShade == nil, windowPicker != nil,
              let connection, let picture = viewerModeState?.mirrorPictureScope else { return false }
        if hasReusableMirrorPreviews { return true }
        if let request = mirrorPreviewRequest, request.connection === connection, request.picture == picture {
            return await request.task.value
        }
        mirrorPreviewRequest?.task.cancel()
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer { if self.mirrorPreviewRequest?.id == id { self.mirrorPreviewRequest = nil } }
            return await self.requestWindowChoices(showPreviews: true)
        }
        mirrorPreviewRequest = (id, connection, picture, task)
        return await task.value
    }

    var hasReusableMirrorPreviews: Bool {
        guard viewerModePicked == .mirror, viewerModeState?.active == .mirror,
              let picker = windowPicker, pickerOpen, !pickerWantsInstalledApps, pickerQuery.isEmpty,
              let connection, pickerMirrorConnection === connection,
              pickerMirrorPictureScope == viewerModeState?.mirrorPictureScope,
              pickerPreviewRequested || picker.previews != WindowPickerState.previewsVersion else { return false }
        return picker.state == .ready || (picker.state == .pending &&
            (pickerPendingReply.map { $0.deadline > .now } ?? true))
    }

    @MainActor
    func requestWindowChoices(allApps: Bool = false, showPreviews: Bool) async -> Bool {
        guard !Task.isCancelled, windowPicker != nil, !switchingWindow, let connection else { return false }
        guard !allApps || windowPicker?.allApps == WindowPickerState.allAppsVersion else { return false }
        if let pending = pickerPendingReply, pending.deadline <= .now { expirePickerReply(pending.id) }
        if let picker = windowPicker, picker.state == .pending,
           (picker.catalog == WindowPickerState.installedCatalog) == allApps,
           !showPreviews || viewerModePicked != .mirror || hasReusableMirrorPreviews { return true }
        let host = sessionHost
        let requestID = UUID()
        pickerRequestID = requestID
        let mirrorPicture = showPreviews && viewerModePicked == .mirror ? viewerModeState?.mirrorPictureScope : nil
        func current() -> Bool {
            !Task.isCancelled && pickerRequestID == requestID && self.connection === connection && sessionHost == host
                && (mirrorPicture == nil || (viewerModePicked == .mirror && viewerModeState?.active == .mirror
                    && viewerModeState?.mirrorPictureScope == mirrorPicture))
        }
        let lookupDeadline = ContinuousClock.now.advanced(by: .seconds(16))
        // A sheet may have been dismissed while the other catalog was still loading.
        // Wait for that lookup to finish before changing modes on the same connection.
        while let picker = windowPicker, picker.state == .pending,
              (picker.catalog == WindowPickerState.installedCatalog) != allApps {
            guard ContinuousClock.now < lookupDeadline else { return false }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return false }
            guard current() else { return false }
        }
        pickerOpen = true
        // Fresh requests are spaced per catalog on the host, and a denial cools down both.
        // Start the view's reply timeout only after we can send on this same connection.
        while let until = [pickerDeniedUntil, pickerLastRequest[allApps]?.advanced(by: .milliseconds(1050))]
            .compactMap({ $0 }).max(), until > .now {
            do { try await Task.sleep(until: until, clock: .continuous) }
            catch { return false }
            guard current(), pickerOpen else { return false }
        }
        guard current(), let picker = windowPicker, !switchingWindow, sceneInFront else { return false }
        if mirrorPicture != nil, hasReusableMirrorPreviews { return true }
        if picker.state == .pending { return mirrorPicture == nil || hasReusableMirrorPreviews }
        let icons = picker.icons == WindowPickerIcon.version ? true : nil
        let reopenLast = !allApps && picker.reopenLast == WindowPickerState.reopenLastVersion ? true : nil
        let previewMode = viewerModePicked == nil
            || (viewerModePicked == .mirror && viewerModeState?.active == .mirror)
            || (viewerModePicked == .windows && viewerModeState?.active == .windows)
        let previews = showPreviews && previewMode && !allApps
            && picker.previews == WindowPickerState.previewsVersion
        let perWindow = previews && picker.windowPreviews == WindowPickerState.windowPreviewsVersion
        guard sendWindowPicker(.init(action: .request, icons: icons, reopenLast: reopenLast,
                                     allApps: allApps ? true : nil, previews: previews ? true : nil,
                                     windowPreviews: perWindow ? true : nil,
                                     offscreenPreviews: perWindow && picker.offscreenPreviews == WindowPickerState.offscreenPreviewsVersion ? true : nil),
                               on: connection) else { return false }
        pickerWantsInstalledApps = allApps
        pickerQuery = ""
        pickerSearchRequest = nil
        pickerPages = nil
        clearPickerPreviews()
        pickerPreviewRequested = previews
        pickerMirrorPictureScope = mirrorPicture
        pickerMirrorConnection = mirrorPicture == nil ? nil : connection
        pickerLastRequest[allApps] = .now
        windowPicker = WindowPickerState(state: .pending, icons: picker.icons, reopenLast: picker.reopenLast,
                                         allApps: picker.allApps, catalog: allApps ? WindowPickerState.installedCatalog : nil,
                                         search: picker.search, previews: picker.previews,
                                         windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews,
                                         mirrorFocus: picker.mirrorFocus)
        armPickerReplyWait(requestID)
        return true
    }

    private func armPickerReplyWait(_ requestID: UUID) {
        guard let connection else { return }
        cancelPickerReplyWait()
        pickerPendingReply = (requestID, connection, sessionHost, pickerMirrorPictureScope,
                              pickerWantsInstalledApps, .now.advanced(by: .seconds(3)))
        let timeout = DispatchWorkItem { [weak self] in self?.expirePickerReply(requestID) }
        pickerReplyTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
    }

    private func cancelPickerReplyWait() {
        pickerReplyTimeout?.cancel()
        pickerReplyTimeout = nil
        pickerPendingReply = nil
    }

    private func expirePickerReply(_ requestID: UUID) {
        guard let pending = pickerPendingReply, pending.id == requestID else { return }
        cancelPickerReplyWait()
        guard self.connection === pending.connection, sessionHost == pending.host,
              pending.picture == nil || (viewerModePicked == .mirror && viewerModeState?.active == .mirror
                  && viewerModeState?.mirrorPictureScope == pending.picture),
              pickerOpen, pickerQuery.isEmpty, pickerSearchRequest == nil,
              lockWhy == nil, lockShade == nil,
              let picker = windowPicker, picker.state == .pending,
              (picker.catalog == WindowPickerState.installedCatalog) == pending.installed else { return }
        pickerPreviewRequested = false
        pickerMirrorPictureScope = nil
        pickerMirrorConnection = nil
        pickerRequestID = nil
        pickerPages = nil
        windowPicker = WindowPickerState(state: .available, icons: picker.icons, reopenLast: picker.reopenLast,
                                         allApps: picker.allApps, search: picker.search, previews: picker.previews,
                                         windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews,
                                         mirrorFocus: picker.mirrorFocus)
    }

    func closeWindowPicker() {
        if pickerOpen, !pickerWantsInstalledApps, windowPicker?.previews == WindowPickerState.previewsVersion,
           let connection {
            _ = sendWindowPicker(.init(action: .cancelPreviews), on: connection)
        }
        clearWindowPickerPages()
        if let picker = windowPicker, picker.state == .ready {
            windowPicker = WindowPickerState(state: .available, icons: picker.icons, reopenLast: picker.reopenLast,
                                             allApps: picker.allApps, search: picker.search, previews: picker.previews,
                                             windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews)
        }
    }

    private func clearPickerPreviews() {
        pickerPreviewOffer = nil
        pickerPreviewChoices = nil
        if !pickerPreviews.isEmpty { pickerPreviews.removeAll() }
    }

    private func clearWindowPickerPages() {
        cancelPickerReplyWait()
        pickerRequestID = nil
        mirrorPreviewRequest?.task.cancel()
        mirrorPreviewRequest = nil
        clearPickerPreviews()
        pickerPreviewRequested = false
        pickerMirrorPictureScope = nil
        pickerMirrorConnection = nil
        pickerOpen = false
        pickerWantsInstalledApps = false
        pickerPages = nil
        pickerQuery = ""
        pickerSearchRequest = nil
    }

    @discardableResult
    func searchWindowChoices(_ query: String) -> Bool {
        guard pickerOpen, pickerSearchRequest == nil, pickerPages == nil, !switchingWindow,
              let connection, let picker = windowPicker, picker.state == .ready, picker.search == 1,
              let offer = picker.offer, WindowPickerMessage.isValidQuery(query) else { return false }
        guard sendWindowPicker(.init(action: .request, offer: offer, page: 0, query: query), on: connection) else { return false }
        cancelPickerReplyWait()
        pickerRequestID = nil
        pickerQuery = query
        pickerSearchRequest = (offer, query)
        return true
    }

    func cancelWindowSearch() {
        guard pickerSearchRequest != nil else { return }
        pickerSearchRequest = nil
        pickerPages = nil
        pickerQuery = ""
        if let picker = windowPicker {
            setWindowPicker(.init(state: .available, icons: picker.icons, reopenLast: picker.reopenLast,
                                  allApps: picker.allApps, search: picker.search, previews: picker.previews,
                                             windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews))
        }
    }

    @discardableResult
    func chooseWindow(offer: String, id: String) -> Bool {
        guard (!hasNegotiatedViewerModes || (viewerModePicked == .windows && viewerModeState?.active == .windows)),
              !switchingWindow, pickerSearchRequest == nil, let connection, let picker = windowPicker, picker.state == .ready,
              picker.offer == offer, picker.choices?.contains(where: { $0.id == id }) == true else { return false }
        let macID = session?.macID
        let pin = macID.flatMap { savedMac($0)?.fingerprintData }
        if active != .none, (pin == nil || sessionHost == nil) { return false }
        cancelScopedDivider()
        guard sendWindowPicker(.init(action: .choose, offer: offer, id: id), on: connection) else { return false }
        updateScopedDivider(nil, from: connection)
        sound.discardScopedGrant(owner: ObjectIdentifier(connection))
        scopedAudioGrantChanged(nil)
        scopedMicrophoneGrantChanged(nil)
        let selection = WindowSelection(source: active, launchID: sessionHost, macID: macID, pin: pin)
        windowSelection = selection
        closeWindowPicker()
        expireWindowSelection(selection)
        return true
    }

    private func sendWindowPicker(_ request: WindowPickerMessage, on connection: NWConnection) -> Bool {
        guard connected, hostScopedWindow, lockWhy == nil,
              UIApplication.shared.applicationState == .active else { return false }
        let message = StreamMessage(kind: .windowPicker, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(request))
        return link.sendOnCurrent(message.serialized(), connection: connection)
    }

    // MARK: The Mac's Dock (kind 218, MacDock.swift)

    /// The Mac serves its Dock's apps to this session (`WindowList.macDock`). An older Mac does not: the Dock then
    /// keeps its build 293 tiles.
    @Published private(set) var macDockAdvertised = false
    /// This session's last catalog: kept while the same session lasts, so the Dock updates in place when the next
    /// arrives. Its ids name nothing after the session.
    @Published private(set) var macDock: MacDockCatalog?
    /// Each app's icon from the catalog, by app id.
    @Published private(set) var macDockIcons: [String: UIImage] = [:]
    private var macDockRequestedAt: ContinuousClock.Instant?
    private var macDockMode: ViewerMode?
    /// The open under way and whether it chose a window (App Windows) rather than bringing an app up in Mirror.
    private var macDockOpening: (offer: String, id: String, choosesWindow: Bool)?
    /// A copy list the Mac offered and this device has not picked or cancelled. Nil sends nothing.
    @Published var macDockCopies: MacDockCopyOffer?
    /// Decoded Dock icons by their encoded image, for this session (at most 128).
    private var macDockIconCache: [String: UIImage] = [:]

    /// Asks the Mac for a fresh catalog: when the Dock opens, after an open, when the mode changes. At most every 2 s
    /// unless `force`.
    func requestMacDock(force: Bool = false) {
        guard macDockAdvertised, let connection else { return }
        let now = ContinuousClock.now
        if !force, let last = macDockRequestedAt, now - last < .seconds(2) { return }
        if sendMacDock(MacDockRequest(action: .request), on: connection) { macDockRequestedAt = now }
    }

    /// One tap on a Dock app. In Full Screen Mirror it needs the live control grant; in App Windows it is a window
    /// choice, with the picker's switching state until the new window arrives or the Mac says why not.
    @discardableResult
    func openMacDockApp(_ id: String) -> Bool {
        guard macDockAdvertised, let catalog = macDock, let app = catalog.apps.first(where: { $0.id == id }),
              let connection, lockWhy == nil else { return false }
        let mirror = viewerModePicked == .mirror && viewerModeState?.active == .mirror
        let windows = viewerModePicked == .windows && viewerModeState?.active == .windows
        guard viewerModePending == nil, mirror || windows else { return false }
        // A Mirror tap names the control grant it was made under, so the Mac refuses it after Stop Control.
        var control: String?
        if mirror {
            guard let scope = mirrorInputScope else {
                viewerModeNotice = viewerMirror?.controlScope != nil ? "Control is still connecting." : "Start Control to open apps from the Dock."
                return false
            }
            control = scope
        } else {
            guard !switchingWindow, pickerSearchRequest == nil else { return false }
        }
        let request = MacDockRequest.open(offer: catalog.offer, id: id, control: control, choose: true)
        guard sendMacDock(request, on: connection) else { return false }
        macDockOpening = (catalog.offer, id, windows)
        if windows {
            let macID = session?.macID
            let pin = macID.flatMap { savedMac($0)?.fingerprintData }
            cancelScopedDivider()
            let selection = WindowSelection(source: active, launchID: sessionHost, macID: macID, pin: pin)
            windowSelection = selection
            closeWindowPicker()
            expireWindowSelection(selection)
        } else {
            onCaretMayMove?()
            retireVisibleMirrorFieldFocus()
            viewerModeNotice = "Opening \(app.name)…"
        }
        return true
    }

    /// The clock time plus the front window, "No open window", or "Hidden", for one row of "Which <name>?".
    func macDockCopyChoiceTitle(_ copy: MacDockCopy) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        let time = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(copy.launched)))
        let trimmed = copy.detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let part = trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? "No open window"
        return "\(copy.label), Opened \(time) · \(part)"
    }

    /// One row of the copy list. The preamble matches `openMacDockApp`: Mirror names the live control scope, and
    /// App Windows sets a window selection and closes the picker. Cancel does not call this.
    @discardableResult
    func openMacDockCopy(_ id: String) -> Bool {
        guard let pending = macDockCopies, let copy = pending.copies.first(where: { $0.id == id }),
              let connection, lockWhy == nil else { return false }
        let mirror = viewerModePicked == .mirror && viewerModeState?.active == .mirror
        let windows = viewerModePicked == .windows && viewerModeState?.active == .windows
        guard viewerModePending == nil, mirror || windows, windows == pending.choosesWindow else { return false }
        var control: String?
        if mirror {
            guard let scope = mirrorInputScope else {
                viewerModeNotice = viewerMirror?.controlScope != nil ? "Control is still connecting." : "Start Control to open apps from the Dock."
                return false
            }
            control = scope
        } else {
            guard !switchingWindow, pickerSearchRequest == nil else { return false }
        }
        let request = MacDockRequest.openCopy(offer: pending.offer, id: id, control: control)
        guard sendMacDock(request, on: connection) else { return false }
        macDockCopies = nil
        macDockOpening = (pending.offer, id, windows)
        if windows {
            let macID = session?.macID
            let pin = macID.flatMap { savedMac($0)?.fingerprintData }
            cancelScopedDivider()
            let selection = WindowSelection(source: active, launchID: sessionHost, macID: macID, pin: pin)
            windowSelection = selection
            closeWindowPicker()
            expireWindowSelection(selection)
        } else {
            onCaretMayMove?()
            retireVisibleMirrorFieldFocus()
            viewerModeNotice = "Opening \(pending.name)…"
        }
        return true
    }

    /// Cancel, a mode change, or the dialog closing without a pick. Sends nothing.
    func cancelMacDockCopies() {
        if macDockCopies != nil { macDockCopies = nil }
    }

    private func sendMacDock(_ request: MacDockRequest, on connection: NWConnection) -> Bool {
        guard connected, pairedMacIsCurrent, hostScopedWindow, lockWhy == nil,
              UIApplication.shared.applicationState == .active else { return false }
        let message = StreamMessage(kind: .macDock, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(request))
        return link.sendOnCurrent(message.serialized(), connection: connection)
    }

    /// A list says whether the Mac still serves its Dock. A mode change asks for a catalog bound to the new mode.
    private func updateMacDock(_ list: WindowList, locked: Bool) {
        let advertised = !locked && pairedMacIsCurrent && list.scopedWindow == true && list.macDock == MacDock.version
        if macDockAdvertised != advertised { macDockAdvertised = advertised }
        guard advertised else {
            clearMacDock()
            return
        }
        let mode = list.viewerModes?.active
        if mode != macDockMode {
            // The Mac's ids belong to the mode they were given under: drop them and ask again.
            macDockMode = mode
            macDockOpening = nil
            if macDockCopies != nil { macDockCopies = nil }
            if macDock != nil { macDock = nil }
            if mode == .mirror || mode == .windows { requestMacDock(force: true) }
        }
    }

    private func clearMacDock() {
        if macDock != nil { macDock = nil }
        if !macDockIcons.isEmpty { macDockIcons = [:] }
        macDockRequestedAt = nil
        macDockMode = nil
        macDockOpening = nil
        if macDockCopies != nil { macDockCopies = nil }
        macDockIconCache = [:]
        if macDockAdvertised { macDockAdvertised = false }
    }

    private func receivedMacDock(_ message: MacDockMessage) {
        guard macDockAdvertised else { return }
        switch message {
        case .catalog(let catalog):
            // Each image is decoded once for the session: a new catalog of the same apps redraws in place.
            var icons: [String: UIImage] = [:]
            for app in catalog.apps {
                guard let encoded = app.iconPNG else { continue }
                if let image = macDockIconCache[encoded] {
                    icons[app.id] = image
                } else if let png = WindowPickerIcon.png(encoded), let image = UIImage(data: png) {
                    if macDockIconCache.count >= MacDock.maxApps * 2 { macDockIconCache = [:] }
                    macDockIconCache[encoded] = image
                    icons[app.id] = image
                }
            }
            macDock = catalog
            macDockIcons = icons
        case .result(let result):
            guard let opening = macDockOpening, opening.offer == result.offer, opening.id == result.id else { return }
            macDockOpening = nil
            if let choose = result.choose {
                if opening.choosesWindow {
                    windowSelection = nil
                } else if viewerModeState?.note == nil {
                    viewerModeNotice = nil
                }
                let name = macDock?.apps.first(where: { $0.id == result.id })?.name ?? "app"
                macDockCopies = MacDockCopyOffer(offer: choose.offer, name: name, copies: choose.copies,
                                                 choosesWindow: opening.choosesWindow)
                requestMacDock(force: true)
                return
            }
            if opening.choosesWindow {
                if !result.opened {
                    if windowSelection != nil { failWindowSelection(note: result.note) }
                } else if windowSelection != nil, case .window = active {
                    // The Mac answers after its grant settles (the new window's list comes first on this
                    // connection), or at once when the app was already the shared one.
                    windowSelection = nil
                }
            } else if result.opened {
                if viewerModeState?.note == nil { viewerModeNotice = nil }
            } else {
                viewerModeNotice = result.note.map { SafeText.label($0, limit: MacDock.maxNote) } ?? "The Mac couldn’t open that app."
            }
            requestMacDock(force: true)
        }
    }

    private func updateWindowPicker(_ list: WindowList, locked: Bool) {
        guard list.scopedWindow == true, list.active != .desktop || ViewerModeState.mirrorPictureScope(in: list, paired: pairedMacIsCurrent) != nil,
              !locked,
              let picker = list.windowPicker, picker.version == WindowPickerState.version else {
            if viewerModePicked == .mirror { clearWindowPickerPages() }
            if windowPicker != nil { windowPicker = nil }
            return
        }
        let installed = picker.catalog == WindowPickerState.installedCatalog
        if pickerOpen && (picker.state == .pending || picker.state == .ready),
           installed != pickerWantsInstalledApps { return }
        if picker.catalog != nil && (!installed || picker.allApps != WindowPickerState.allAppsVersion) { return }
        if picker.state == .ready {
            guard picker.query.map(WindowPickerMessage.isValidQuery) ?? true else { return }
            guard (picker.query ?? "") == pickerQuery else { return }
            if let search = pickerSearchRequest, picker.offer != search.offer { return }
        }
        // A validated host list distinguishes its lookup from our locally queued request.
        if picker.state != .ready || !pickerOpen || switchingWindow { cancelPickerReplyWait() }
        if pickerOpen, picker.state == .pending, windowPicker?.state != .pending {
            // The host has now accepted that request. Count spacing from its reply if the link was delayed.
            pickerLastRequest[installed] = .now
        }
        if picker.state != .ready {
            clearPickerPreviews()
            if pickerSearchRequest != nil, picker.state == .pending { return }
            pickerSearchRequest = nil
            pickerQuery = ""
            if picker.state == .denied, windowPicker?.state != .denied {
                // WindowPickerBroker.deniedCooldown, also used by Galaxy.
                pickerDeniedUntil = .now.advanced(by: .seconds(3))
            }
            pickerPages = nil
            setWindowPicker(WindowPickerState(state: picker.state, note: picker.state == .denied ? picker.note : nil,
                                              icons: picker.icons, reopenLast: picker.reopenLast,
                                              allApps: picker.allApps, catalog: picker.catalog, search: picker.search,
                                              previews: picker.previews,
                                             windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews))
        } else if !pickerOpen || switchingWindow {
            clearPickerPreviews()
            setWindowPicker(WindowPickerState(state: .available, icons: picker.icons, reopenLast: picker.reopenLast,
                                              allApps: picker.allApps, search: picker.search, previews: picker.previews,
                                             windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews))
        } else {
            receiveWindowPickerPage(picker)
        }
    }

    private func setWindowPicker(_ picker: WindowPickerState) {
        if windowPicker != picker { windowPicker = picker }
    }

    private func receiveWindowPickerPage(_ picker: WindowPickerState) {
        guard let offer = picker.offer, WindowPickerMessage.isLowercaseUUID(offer),
              let choices = picker.choices, choices.count <= WindowPickerState.maxChoices,
              (picker.page == nil) == (picker.pageCount == nil) else { return }
        let page = picker.page ?? 0
        let pageCount = picker.pageCount ?? 1
        guard (1...WindowPickerState.maxPages).contains(pageCount), (0..<pageCount).contains(page),
              windowPicker?.offer != offer || windowPicker?.query != picker.query || pickerSearchRequest != nil else { return }
        let reopenCount = choices.filter { $0.kind == WindowPickerState.Choice.reopenKind }.count
        if reopenCount > 0 {
            guard !pickerWantsInstalledApps, picker.reopenLast == WindowPickerState.reopenLastVersion,
                  page == 0, reopenCount == 1 else { return }
        }
        if choices.contains(where: { $0.kind == WindowPickerState.Choice.installedKind }) {
            guard pickerWantsInstalledApps, picker.catalog == WindowPickerState.installedCatalog,
                  picker.allApps == WindowPickerState.allAppsVersion else { return }
        }

        if pickerPages?.offer != offer {
            guard page == 0 else { return }
            pickerPages = WindowPickerPages(offer: offer, count: pageCount)
        }
        guard var pages = pickerPages, pages.count == pageCount, pages.next == page,
              choices.allSatisfy({ WindowPickerMessage.isLowercaseUUID($0.id) && pages.ids.insert($0.id).inserted }) else { return }
        cancelPickerReplyWait()
        if pickerPreviewRequested, !pickerWantsInstalledApps, picker.previews == WindowPickerState.previewsVersion,
           pickerPreviewOffer != offer {
            clearPickerPreviews()
            pickerPreviewOffer = offer
        }
        pages.choices.append(contentsOf: choices)
        pages.next += 1
        if pages.next == pageCount {
            pickerPages = nil
            pickerSearchRequest = nil
            var complete = picker
            complete.choices = pages.choices
            complete.page = nil
            complete.pageCount = nil
            if pickerPreviewOffer == offer, pickerPreviewChoices == nil, (picker.query ?? "").isEmpty {
                let offscreen = picker.offscreenPreviews == WindowPickerState.offscreenPreviewsVersion
                    && picker.windowPreviews == WindowPickerState.windowPreviewsVersion
                let eligible = Set(pages.choices.lazy.filter { $0.permitsPreview(offscreen: offscreen) }.map(\.id))
                pickerPreviewChoices = eligible
                // Early pictures can precede their page, but only choices in the complete offer remain.
                if !pickerPreviews.keys.allSatisfy(eligible.contains) {
                    pickerPreviews = pickerPreviews.filter { eligible.contains($0.key) }
                }
            }
            setWindowPicker(complete)
        } else {
            let mirrorPage = pickerMirrorPictureScope != nil && pickerQuery.isEmpty && pickerSearchRequest == nil
            setWindowPicker(WindowPickerState(state: mirrorPage ? .pending : .available, icons: picker.icons,
                                             reopenLast: picker.reopenLast, allApps: picker.allApps, catalog: picker.catalog,
                                             search: picker.search, query: picker.query, previews: picker.previews,
                                             windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews,
                                             mirrorFocus: picker.mirrorFocus))
            let request = WindowPickerMessage(action: .request, offer: offer, page: UInt(pages.next))
            if let connection, sendWindowPicker(request, on: connection) {
                pickerPages = pages
                if mirrorPage { armPickerReplyWait(UUID()) }
            } else {
                pickerPages = nil
                pickerSearchRequest = nil
                pickerQuery = ""
                setWindowPicker(.init(state: .denied, note: "The connection ended while loading the app list.",
                                      icons: picker.icons, reopenLast: picker.reopenLast,
                                      allApps: picker.allApps, search: picker.search, previews: picker.previews,
                                             windowPreviews: picker.windowPreviews, offscreenPreviews: picker.offscreenPreviews))
            }
        }
    }

    func failWindowSelection(note: String? = nil) {
        let detail = note.map { SafeText.label($0, limit: WindowPickerState.maxNote) } ?? ""
        let message = detail.isEmpty ? "The Mac couldn’t share that window." : detail
        if reconnectingWindow {
            EmbeddedNetwork.shared.suppressAutomaticSelection()
            finishDisconnect(status: message)
        } else {
            windowSelection = nil
            windowPickerProblem = message
        }
    }

    private func expireWindowSelection(_ selection: WindowSelection) {
        DispatchQueue.main.asyncAfter(deadline: selection.deadline) { [weak self] in
            guard let self, self.windowSelection?.token == selection.token else { return }
            self.failWindowSelection()
        }
    }

    private func reconnectForWindowSelection() -> Bool {
        guard !appInBackground, let old = session, let reason = goodbye?.reason,
              GoodbyePolicy.acceptsWindowHandoff(reason, hasSelection: windowSelection != nil) else { return false }
        var pending = windowSelection
        if reason == Goodbye.siblingFollow, hostScopedWindow, lockWhy == nil,
           case .window = active, let macID = old.macID, let pin = savedMac(macID)?.fingerprintData,
           let launchID = sessionHost {
            pending = WindowSelection(source: active, launchID: launchID, macID: macID, pin: pin)
        }
        guard var selection = pending, !selection.reconnecting, .now() < selection.deadline, selection.source != .none,
              let macID = selection.macID, old.macID == macID,
              let saved = savedMac(macID), let pin = selection.pin, saved.fingerprintData == pin,
              saved.revoked != true, saved.newKey != true else { return false }
        guard let pairing = old.dialPairing ?? SavedMacPairing(saved), pairing.matches(saved), pairing.pin == pin else { return false }
        selection.dialPairing = pairing
        if let target = old.connectionLink {
            guard target.matches(saved) else { return false }
            selection.handoffRoute = .link(target)
        } else if let peerID = old.embeddedPeerID {
            selection.handoffRoute = .embedded(peerID)
        } else if old.route.isRemote, let candidate = old.candidate {
            selection.handoffRoute = .remote(candidate)
        } else if let endpoint = old.endpoint, let trust = old.home, DiscoveryPolicy.pin(trust) == .key(pin) {
            selection.handoffRoute = .home(endpoint, name: hostName, peerToPeer: old.route == .direct)
        } else {
            return false
        }
        windowSelection = selection
        reconnect = nil
        if reason == Goodbye.siblingFollow { expireWindowSelection(selection) }
        resetWindowSelectionConnection()
        dialWindowSelection(selection)
        return true
    }

    private func resetWindowSelectionConnection() {
        let oldConnection = connection
        connection = nil
        oldConnection?.cancel()
        tearDown(status: "Switching window…", restartSearch: false, preserveWindowSelection: true)
    }

    func retryWindowSelection() {
        guard let selection = windowSelection, selection.reconnecting else { return }
        resetWindowSelectionConnection()
        scheduleWindowSelectionRetry(selection)
    }

    private func scheduleWindowSelectionRetry(_ selection: WindowSelection) {
        // Match Galaxy's retry spacing while keeping the original pick or follow deadline.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.dialWindowSelection(selection)
        }
    }

    private func dialWindowSelection(_ selection: WindowSelection) {
        guard windowSelection?.token == selection.token, connection == nil, remoteDial == nil else { return }
        guard !appInBackground, .now() < selection.deadline, let route = selection.handoffRoute,
              let macID = selection.macID, let pin = selection.pin, let saved = savedMac(macID),
              saved.fingerprintData == pin, saved.revoked != true, saved.newKey != true,
              let pairing = selection.dialPairing, pairing.matches(saved) else {
            failWindowSelection()
            return
        }
        switch route {
        case .embedded(let peerID):
            guard saved.embeddedPeerID == peerID else { failWindowSelection(); return }
            if let peer = EmbeddedNetwork.shared.snapshot.peers.first(where: { $0.id == peerID && $0.online }) {
                dialSaved(macID, why: .tap, embeddedPeer: peer)
            }
        case .remote(let candidate):
            dialSaved(macID, why: .tap, handoffCandidate: candidate)
        case .link(let target):
            guard target.matches(saved) else { failWindowSelection(); return }
            dialSaved(macID, why: .connectionLink, linkTarget: target)
        case .home(let endpoint, let name, let peerToPeer):
            connect(to: endpoint, name: name, peerToPeer: peerToPeer, macID: macID, trust: .saved(pin: pin),
                    dialPairing: pairing)
        }
        if connection == nil, remoteDial == nil { scheduleWindowSelectionRetry(selection) }
    }

    func cancelWindowSelection() {
        guard reconnectingWindow else { return }
        EmbeddedNetwork.shared.suppressAutomaticSelection()
        finishDisconnect(status: "Window switch canceled.")
    }
    @Published var hostTerminalInput: Int?
    @Published private var grantedScopedField: ScopedFieldTarget?

    struct ScopedFieldTarget: Hashable {
        let token: String
        let source: StreamSource
        let startedAt: Date
        let connection: NWConnection

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.token == rhs.token && lhs.source == rhs.source && lhs.startedAt == rhs.startedAt && lhs.connection === rhs.connection
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(token)
            hasher.combine(source)
            hasher.combine(startedAt)
            hasher.combine(ObjectIdentifier(connection))
        }
    }

    struct ScopedFieldInsertion: Equatable {
        let target: ScopedFieldTarget
        var outcome: ScopedFieldEditReply.Outcome?
    }

    @Published private(set) var scopedFieldInsertion: ScopedFieldInsertion?
    private var scopedFieldInsertDeadline: DispatchWorkItem?
    @Published private(set) var inlineFieldTarget: ScopedFieldTarget?
    private(set) var inlineFieldMultiline = true
    private(set) var inlineFieldLiteralInput = false
    @Published private(set) var inlineFieldIssue: InlineFieldIssue?
    private var inlineFieldDraft: InlineFieldDraft?
    var inlineFieldBackspaceEnabled: Bool { inlineFieldDraft?.backspaceEnabled == true }
    var inlineFieldSubmitEnabled: Bool { inlineFieldDraft?.submitEnabled == true }
    private var inlineFieldDeadline: DispatchWorkItem?
    private var inlineSupersededField: ScopedFieldTarget?

    enum InlineFieldIssue: String {
        case invalidText = "This text is too long or contains unsupported characters."
        case refused = "The Mac couldn’t update the field. Select the field again to continue."
        case unknown = "The Mac couldn’t confirm the latest edit. Check the field before trying again."
    }

    var inlineFieldCanEdit: Bool {
        guard let target = inlineFieldTarget else { return false }
        return inlineFieldDraft != nil && connected && !switchingWindow && lockWhy == nil && lockShade == nil
            && active == target.source && connectedAt == target.startedAt && connection === target.connection
    }

    var scopedFieldTarget: ScopedFieldTarget? {
        guard connected, hostScopedWindow, inlineFieldTarget == nil, lockWhy == nil, let field = grantedScopedField,
              field != inlineSupersededField,
              field.source == active, field.startedAt == connectedAt, connection === field.connection else { return nil }
        return field
    }

    var scopedComposerLabel: String? {
        if scopedFieldTarget != nil { return "Compose text for the selected field" }
        return terminalInputAvailable ? "Compose terminal text" : nil
    }
    /// Network queue only. Nil is an ordinary Sill share.
    private var scopedFrameAdmission: Bool?

    var terminalInputAvailable: Bool {
        guard case .window = active else { return false }
        return connected && hostScopedWindow && hostTerminalInput == 1 && lockWhy == nil
            && scopedFieldTarget == nil && inlineFieldTarget == nil
    }

    var terminalInputUnavailable: Bool {
        guard connected, hostScopedWindow, hostTerminalInput == 0, lockWhy == nil,
              scopedFieldTarget == nil, inlineFieldTarget == nil, case .window(let id) = active else { return false }
        let matches = windows.filter { $0.id == id }
        return matches.count == 1 && matches.first?.bundleID == "com.googlecode.iterm2"
    }

    /// Which trackpad gestures this session's Mac takes (`WindowList.gestures`): 1 for kind 28's
    /// six, nil from a Mac before 2026-09-27, which is sent none (`sendGesture`). Cleared with the
    /// session.
    @Published var hostGestures: Int?
    /// Whether this session's Mac takes a two-finger pinch and turn as its own trackpad gestures
    /// (`WindowList.pinch`: `InputEvent.magnify` and `.rotate`, PinchRouting); nil from a Mac before it,
    /// which is sent neither. Cleared with the session.
    @Published var hostPinch: Int?
    /// Whether the Mac takes an Apple Pencil as a pen (`WindowList.pencil`); nil from a Mac before it, and from
    /// AppShare's app-only list, which never says it (the Pencil stays kind 8 there, inside the window's fence).
    @Published var hostPencil: Int?
    /// Whether the Mac applies kind 8's pen fields to the pointer it posts (`WindowList.pointerTilt`):
    /// 1 is `PointerTilt.generation`. Nil from a Mac before it, to which the Pencil used as the mouse
    /// sends no pressure or tilt. Cleared with the session.
    @Published var hostPointerTilt: Int?
    /// The current catalog's hardware keyboard generation. 1 supports repeat and 2 also maps ISO keys.
    var hostKeyRepeat: Int?
    /// Whether this session's Mac shows that a device records the stream (`WindowList.recordings`, #284): 1 from a
    /// Mac whose menu and log say it, nil from one before it. Settings' recording footnote says which. Cleared
    /// with the session.
    @Published var hostRecordings: Int?
    /// How many stops this session's Mac's Desktop has and which it shows, or comes back to, from 1 (the
    /// main display), with their names (`WindowList.desktopDisplays`, `desktopDisplay`,
    /// `desktopDisplayNames`; DesktopDisplays): the Desktop button's "Desktop 2", its dots, VoiceOver's
    /// "Display 2 of 3, DELL U2723QE" and its tap's kind 47. Nil from a Mac before them, with one stop and
    /// while the Mac is locked. Cleared with the session.
    @Published var hostDesktopDisplays: Int?
    @Published var hostDesktopDisplay: Int?
    @Published var hostDesktopDisplayNames: [String]?
    /// This device's own step (kind 47) waits for the Mac's list that shows where it landed, which VoiceOver
    /// then says ("Display 2 of 3, DELL U2723QE"): the stop shown when the tap went out, and when. Another
    /// device's step moves this button unannounced.
    private var desktopStepSentFrom: (stop: Int?, at: Date)?
    /// The clipboard (kind 32, StreamClient+Clipboard, docs/clipboard-plan.md): what this session's
    /// Mac takes and sends (`WindowList.clipboard`, 1 for text), nil from a Mac before it or with Share
    /// clipboard with devices off. Cleared with the session.
    @Published var hostClipboard: Int?
    // This device's microphone as Sill Microphone (StreamClient+Microphone, docs/microphone-plan.md). Main thread.
    /// The window list's `microphone`: generation 1 or more, 0, or nil (an older Mac, the CLI, a locked Mac).
    @Published var hostMicrophone: Int?
    /// This connection's kind 16 `microphone`, kept across a move's hand-over until the new connection says.
    @Published var micState: MicrophoneState?
    /// The offers and ends this connection has sent (MicrophonePolicy.DeviceLink).
    var micDeviceLink = MicrophonePolicy.DeviceLink()
    /// MicrophoneHub's word: this window is the one, or another of Sill's windows sends the microphone.
    var micChosen = true
    @Published var micOtherWindow = false
    /// An audio interruption (a call) holds the audio.
    @Published var micInterrupted = false
    /// The microphone records and sends now.
    @Published var micRecording = false
    /// The voice engine would not start (AudioOutput.onMicrophoneFailed): no microphone until Sill comes back to the
    /// front or an interruption ends.
    @Published var micInputFailed = false
    var micCapture: MicrophoneCapture?
    /// Why this session's Mac shows nothing of itself (`WindowList.locked`, `offConsole`;
    /// docs/locked-mac-plan.md): its screen is locked, or it is switched to another user. Its lists have no
    /// windows then, it streams a black placeholder, and the Apps drawer and the Settings panel's header
    /// say why where the windows would be (`LockedMac.line`). Nil from a Mac before it. Cleared with the
    /// session.
    @Published var lockWhy: LockedMac.Why? {
        didSet {
            if lockWhy != nil {
                retireManualInput()
                endBackgroundGrace()
                invalidateQuitSharedApp()
            }
        }
    }
    @Published var macSignInOffer: MacSignInOffer?
    @Published var macSignIn: MacSignIn? {
        didSet { if macSignIn != nil { endBackgroundGrace() } }
    }
    @Published var macSignInIssue: String?
    var macSignInHold: MacSignInHold?
    var macSignInHoldTimer: DispatchWorkItem?
    var usedMacSignInTokens: Set<String> = []
    private let macSignInDeliverySlots = DispatchSemaphore(value: 8)
    // The network queue updates the scope before the main thread processes the list. This fences
    // sends from WebKit even while that main-thread update is pending.
    private let macSignInScopeLock = NSLock()
    private var rawMacSignInScope: (owner: ObjectIdentifier, list: MacSignInList)?

    func macSignInScopeAllows(_ offer: MacSignInOffer) -> Bool {
        rawMacSignInList(for: offer)?.offer == offer.scope
    }

    func rawMacSignInList(for offer: MacSignInOffer) -> MacSignInList? {
        macSignInScopeLock.withLock { rawMacSignInListOnLock(for: offer) }
    }

    func sendOnMacSignInScope(_ message: Data, for offer: MacSignInOffer,
                              processed: @escaping @Sendable (NWError?) -> Void) -> Bool {
        macSignInScopeLock.withLock {
            guard rawMacSignInListOnLock(for: offer)?.offer == offer.scope else { return false }
            return link.sendOnCurrent(message, connection: offer.owner, processed: processed)
        }
    }

    func sendMacSignInRenew(_ hold: MacSignInHold) -> Bool {
        macSignInScopeLock.withLock {
            guard hold.phase != .awaitingHandoff, let list = rawMacSignInListOnLock(for: hold.offer),
                  hold.permits(list) else { return false }
            let frame = ScreenSignIn.Frame(op: .renew, token: hold.offer.scope.token)
            return link.sendOnCurrent(MacSignIn.message(frame), connection: hold.offer.owner)
        }
    }

    private func rawMacSignInListOnLock(for offer: MacSignInOffer) -> MacSignInList? {
        guard let rawMacSignInScope, rawMacSignInScope.owner == ObjectIdentifier(offer.owner) else { return nil }
        return rawMacSignInScope.list
    }
    var macLocked: Bool { lockWhy != nil }
    /// The Mac is off console and shows this session anyway, its user's switch on (`WindowList.offConsoleView`,
    /// LockedMac.view; docs/off-console-plan.md): the picture is live and not the Mac's screen, nothing typed
    /// here reaches it, and the stream, the drawer and the Settings panel say so (`LockedMac.viewLine`). With
    /// `lockWhy` `.otherUser`. Cleared with the session.
    @Published var lockView = false
    /// What covers the stream (`LockedMac.Shade`): the Mac locked, then "Unlocking…" until the first
    /// keyframe after the unlock (`unlockingTimeout` at most). The picture under it was cleared at the
    /// lock (`HEVCDisplayView.blank`), so the last frame from before the lock never shows. Cleared with
    /// the session. While one shows the picture is not offered to Picture in Picture (#291).
    @Published var lockShade: LockedMac.Shade? {
        didSet {
            if lockShade != nil { retireManualInput(); endBackgroundGrace() }
            if (lockShade == nil) != (oldValue == nil) { PictureInPictureHub.shared.update() }
        }
    }
    /// "Unlocking…"'s timeout.
    private var lockShadeExpiry: DispatchWorkItem?
    /// The chip "Paste on ‹Mac›" is offered (ClipboardPolicy.offersChip) until it is used, dismissed or
    /// its time is up; the stream screen hides it while something is open over the stream.
    @Published var clipboardChip = false
    /// "Sent to ‹Mac›’s clipboard…" or "Too long to send…", for a moment after a Paste.
    @Published var clipboardNote: ClipboardNote?
    /// The stream's recording on this device (#284, docs/recording-plan.md; StreamClient+Recording): its phase and
    /// the light's numbers, and the note after it (its own, never the clipboard's). Main thread.
    @Published var recording = RecordingStatus()
    @Published var recordingNote: RecordingNote?
    /// The recording's recorder, from "1" until its stop; its endings' observers; what its count and its
    /// "Starting…" scheduled (cancelled by a newer generation). Main thread.
    var recorder: StreamRecorder?
    var recordingObservers: [NSObjectProtocol] = []
    var recordingGeneration = 0
    var recordingStart = RecordingStart()
    var recordingNoteExpiry: DispatchWorkItem?
    /// When the last recording ended (systemUptime): the device's auto-lock counts from it (DeviceIdlePolicy).
    var recordingEndedAt: TimeInterval?
    /// When anybody on this connection last asked the Mac for a keyframe (kind 44: the picture's recovery,
    /// Disconnect's fresh picture, the recording), systemUptime: the recording keeps the Mac's second from it
    /// (RecordingPolicy.keyframeAsk). Main thread.
    var lastKeyframeAskAt: TimeInterval?
    /// This connection sent its subscription and no stop since (ClipboardPolicy.deviceSubscription).
    var clipboardSubscribed = false
    /// What the last subscription said of images (Include Images, `{"accepts":2}` or `{}`).
    var clipboardSubscribedImages = false
    /// When Sill last became active: a session that starts soon after gets the chip's look too.
    var clipboardActivatedAt: TimeInterval?
    /// What this device sent last, and its clipboard's change count right after: the Mac's echo of it
    /// is not written again (ClipboardPolicy.deviceWrites).
    var clipboardSent: ClipboardPolicy.Sent?
    var clipboardChipExpiry: DispatchWorkItem?
    var clipboardNoteExpiry: DispatchWorkItem?
    /// The chip is on screen (StreamScreen: nothing open over the stream, no note in its place), its time
    /// on screen so far, since when that counts, and whether VoiceOver was told it came; Sill is active
    /// (ClipboardPolicy.chipCounts: its 20 s run only while all say so, and VoiceOver is off).
    var clipboardChipOnScreen = false
    var clipboardChipShownFor: TimeInterval = 0
    var clipboardChipCountingSince: TimeInterval?
    var clipboardChipAnnounced = false
    var clipboardAppActive = UIApplication.shared.applicationState == .active
    /// A Paste waiting for the pong that says the Mac has read it (ClipboardPolicy.receiptLength), and
    /// its timeout (`receiptWait`).
    var clipboardReceipt: ClipboardReceipt?
    var clipboardReceiptExpiry: DispatchWorkItem?
    /// A receipt's ⌘V (paste right away: ClipboardPolicy.pastesOnReceipt) during its `pasteDelay`;
    /// the session's end cancels it.
    var clipboardPasteWork: DispatchWorkItem?
    /// This device's path (status, interfaces, cost), for "did it leave home since the loss".
    var pathSignature = ""
    var pathMonitor: NWPathMonitor?
    /// After a pairing: no session within 10 s leaves the Mac as a saved row.
    var afterPairingWatch: DispatchWorkItem?
    /// The secret of the code the scanner last started a pairing with: after that pairing failed,
    /// the scanner's own re-readings of the same code are ignored (StreamClient.scanned).
    var lastScannedSecret: Data?
    /// Counts pairings started and cancelled: the silent retry after a "busy" answer runs only if
    /// no other pairing started, and nobody cancelled, while it waited.
    var pairingAttempt = 0

    enum AppleUpdateState {
        case checking
        case offered(FileTransfer.AppleUpdateOffer)
        case installing
        case note(String)
    }

    private struct AppleUpdateRequest {
        let id: String
        let owner: NWConnection
    }

    @Published private(set) var appleUpdateOffered = false
    @Published private(set) var appleUpdateState: AppleUpdateState = .checking
    private var appleUpdateRequest: AppleUpdateRequest?

    @Published private(set) var macTerminalOffered = false
    @Published private(set) var macTerminalResumeOffered = false
    @Published private(set) var macTerminalPersistenceOffered = false
    @Published private(set) var macTerminalScene: String?
    private let macTerminalSessions = MacTerminalSessionStore()
    @Published private(set) var macTerminal: MacTerminalPanelSession? {
        didSet { if macTerminal?.id != oldValue?.id { inputGrantRevision &+= 1 } }
    }
    @Published var macTerminalNotice: String?
    private let macTerminalOfferLock = NSLock()
    private var macTerminalOfferOwner: ObjectIdentifier?
    private var macTerminalWireID: UUID?
    private let macTerminalDeliverySlots = DispatchSemaphore(value: 256)
    private let macTerminalOverflowSlot = DispatchSemaphore(value: 1)

    func attachMacTerminalScene(_ scene: UIWindowScene?) {
        guard let scene, scene.activationState != .unattached else { return }
        let identifier = scene.session.persistentIdentifier
        if macTerminalScene != identifier { macTerminalScene = identifier }
    }

    private(set) lazy var fileSender = AppleFileSender(self)
    @Published private(set) var hostFileReceiveOffered = false
    private var uploadWireOwner: ObjectIdentifier?
    private var uploadWireRevision: UInt64 = 0
    private var uploadWireGrant: UUID?

    private var fileSceneInBackground = true
    private var fileSceneLifetime = UUID()
    private weak var backgroundUploadSocket: NWConnection?
    private weak var fileViewerScene: UIWindowScene?
    private var fileSceneObservers: [NSObjectProtocol] = []

    func attachFileScene(_ scene: UIWindowScene?) {
        // A picker or view replacement can detach this view while its scene stays foreground.
        // Keep observing the scene until UIKit disconnects it or another scene takes its place.
        guard let scene else { return }
        if scene.activationState == .unattached {
            if fileViewerScene === scene { detachFileScene() }
            return
        }
        if fileViewerScene !== scene {
            if !fileSceneObservers.isEmpty { detachFileScene() }
            fileViewerScene = scene
            for name in [UIScene.didEnterBackgroundNotification, UIScene.didDisconnectNotification, UIScene.didActivateNotification] {
                let observer = NotificationCenter.default.addObserver(forName: name, object: scene, queue: .main) { [weak self, weak scene] _ in
                    guard let self, let scene, self.fileViewerScene === scene else { return }
                    if name == UIScene.didDisconnectNotification { self.detachFileScene() }
                    else { self.setFileSceneBackground(name == UIScene.didEnterBackgroundNotification) }
                }
                fileSceneObservers.append(observer)
            }
        }
        switch scene.activationState {
        case .background: setFileSceneBackground(true)
        case .foregroundActive: setFileSceneBackground(false)
        default: break
        }
    }

    private func endFileSceneLifetime() {
        fileSender.clear()
        fileSceneLifetime = UUID()
    }

    private func detachFileScene() {
        endFileSceneLifetime()
        fileSceneObservers.forEach(NotificationCenter.default.removeObserver)
        fileSceneObservers.removeAll()
        fileViewerScene = nil
        fileSceneInBackground = true
        syncWholeMacFileScene()
    }

    private func setFileSceneBackground(_ background: Bool) {
        if background && !fileSceneInBackground { endFileSceneLifetime() }
        fileSceneInBackground = background
        syncWholeMacFileScene()
    }

    private func syncWholeMacFileScene() {
        guard !hostScopedWindow, let socket = connection, pairedMacIsCurrent else { return }
        if fileSceneInBackground {
            guard hostFileReceiveOffered, backgroundUploadSocket !== socket else { return }
            backgroundUploadSocket = socket
        } else {
            guard backgroundUploadSocket === socket else { return }
            backgroundUploadSocket = nil
        }
        let goodbye = Goodbye(reason: fileSceneInBackground ? "background" : "foreground")
        let message = StreamMessage(kind: .goodbye, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(goodbye))
        link.sendControl(message.serialized(), on: socket)
    }

    func uploadOwner(_ requirement: AppleFileSender.SceneRequirement = .active) -> AppleFileSender.Owner? {
        guard let scene = fileViewerScene, scene.activationState != .unattached else { return nil }
        switch requirement {
        case .active:
            guard !fileSceneInBackground, !appInBackground, sceneInFront, scene.activationState == .foregroundActive else { return nil }
        case .foreground:
            guard !fileSceneInBackground, !appInBackground,
                  scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { return nil }
        case .attached: break
        }
        return pairedUploadOwner()
    }

    func pictureDropOwner(in scene: UIWindowScene) -> AppleFileSender.Owner? {
        guard fileViewerScene === scene, owningViewerScene === scene,
              let owner = uploadOwner(), owner.hostGrant != nil else { return nil }
        return owner
    }

    private func pairedUploadOwner() -> AppleFileSender.Owner? {
        guard fileViewerScene != nil, hostFileReceiveOffered, freshPictureWait == nil, let socket = connection,
              let pairing = currentMacTerminalPairing, let launch = sessionHost,
              canReceiveFile(on: socket, requireForeground: false) else { return nil }
        return fileWireLock.withLock {
            guard uploadWireOwner == ObjectIdentifier(socket), fileWireOwner == uploadWireOwner else { return nil }
            return .init(sceneLifetime: fileSceneLifetime, grant: uploadWireRevision, hostGrant: uploadWireGrant,
                         socket: socket, pairing: pairing, launch: launch)
        }
    }

    func canUpload(_ owner: AppleFileSender.Owner, _ requirement: AppleFileSender.SceneRequirement = .active) -> Bool {
        uploadOwner(requirement) == owner
    }

    func sendSavedPath(_ bytes: Data, to owner: AppleFileSender.Owner) -> Bool {
        guard canUpload(owner) else { return false }
        return fileWireLock.withLock {
            guard uploadWireOwner == ObjectIdentifier(owner.socket), fileWireOwner == uploadWireOwner,
                  uploadWireRevision == owner.grant else { return false }
            return link.sendOnCurrent(bytes, connection: owner.socket)
        }
    }

    func sendUpload(_ frame: UploadWire.Frame, _ owner: AppleFileSender.Owner) -> Bool {
        guard connection === owner.socket, let data = frame.encoded() else { return false }
        let bytes = StreamMessage(kind: .fileTransfer, timestamp: Date().timeIntervalSince1970,
                                  isKeyframe: false, payload: data).serialized()
        if case .cancel = frame {
            // UIKit may already report .unattached while we retire the original scene's transfer.
            guard pairedUploadOwner() == owner else { return false }
        } else {
            guard canUpload(owner, .foreground) else { return false }
        }
        return fileWireLock.withLock {
            guard uploadWireOwner == ObjectIdentifier(owner.socket), fileWireOwner == uploadWireOwner,
                  uploadWireRevision == owner.grant else { return false }
            return link.sendOnCurrent(bytes, connection: owner.socket)
        }
    }

    private(set) lazy var fileReceiver = AppleFileReceiver(client: self)
    private let fileDeliverySlots = DispatchSemaphore(value: 16)
    private let fileOverflowSlot = DispatchSemaphore(value: 1)
    private let fileWireLock = NSLock()
    private var fileWireOwner: ObjectIdentifier?
    private var fileWireEnded: ObjectIdentifier?
    private var fileWireRevision: UInt64 = 0

    private func readUploadGrant(_ advertised: String?, offered: Bool, on socket: NWConnection) -> (revision: UInt64, changed: Bool)? {
        let token = offered ? advertised.flatMap(UUID.init(uuidString:)) : nil
        return fileWireLock.withLock {
            guard connection === socket else { return nil }
            let changed = uploadWireGrant != token
            if changed || !offered {
                uploadWireOwner = nil
                uploadWireGrant = token
                uploadWireRevision &+= 1
            }
            return offered ? (uploadWireRevision, changed) : nil
        }
    }

    private func applyFileWireList(on socket: NWConnection, fileRevision: UInt64?, upload: (revision: UInt64, changed: Bool)?) {
        if upload?.changed == true { fileSender.clear() }
        guard let fileRevision else { return }
        // Rearm on main after preceding lock UI has invalidated its receipt. A later list
        // or goodbye may already have been read, so only rearm the matching revisions.
        fileWireLock.withLock {
            let owner = ObjectIdentifier(socket)
            if self.fileWireRevision == fileRevision, fileWireEnded != owner {
                fileWireOwner = owner
                if let upload, uploadWireRevision == upload.revision { uploadWireOwner = owner }
            }
        }
    }

    private var pairedMacIsCurrent: Bool {
        guard let session, let id = session.macID, let mac = savedMac(id),
              mac.revoked != true, mac.newKey != true, let pin = mac.fingerprintData else { return false }
        if let owner = connection, link.removalRecorded(on: owner) { return false }
        guard session.dialPairing?.matches(mac) != false else { return false }
        return session.route.isRemote ? session.remotePin == pin : session.home == .saved(pin: pin)
    }

    private func recheckPairedSessionTrust() {
        if let grace = backgroundGrace, grace.pairing != currentMacTerminalPairing {
            endBackgroundGrace()
        }
        if let persistence = macTerminal?.persistence, persistence.pairing != currentMacTerminalPairing {
            closeMacTerminal()
        }
        guard !pairedMacIsCurrent else { return }
        retireManualInput()
        appleUpdateOffered = false
        if appleUpdateRequest != nil { endAppleUpdate("The update connection ended.") }
        invalidateQuitSharedApp()
        clearScopedFrameRate()
        fileReceiver.interrupt()
        fileSender.clear()
        hostFileReceiveOffered = false
        if macTerminalOffered {
            macTerminalOffered = false
            closeMacTerminal()
        }
        macTerminalResumeOffered = false
        macTerminalPersistenceOffered = false
    }

    private func fileSessionEligible(on owner: NWConnection, requireForeground: Bool) -> Bool {
        connected && connection === owner && pairedMacIsCurrent && goodbye == nil
            && lockWhy == nil && lockShade == nil && macSignIn == nil
            && (!requireForeground || (sceneInFront && !appInBackground))
    }

    func canReceiveFile(on owner: NWConnection, requireForeground: Bool = true) -> Bool {
        fileSessionEligible(on: owner, requireForeground: requireForeground)
            && fileWireLock.withLock { fileWireOwner == ObjectIdentifier(owner) }
    }

    func sendFileControl(_ control: FileTransfer.Message, on owner: NWConnection) -> Bool {
        guard connection === owner, let payload = control.encoded() else { return false }
        let message = StreamMessage(kind: .fileTransfer, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: payload)
        if case .cancel = control { return link.sendOnCurrent(message.serialized(), connection: owner) }
        guard fileSessionEligible(on: owner, requireForeground: true) else { return false }
        return fileWireLock.withLock {
            guard fileWireOwner == ObjectIdentifier(owner) else { return false }
            return link.sendOnCurrent(message.serialized(), connection: owner)
        }
    }

    func checkAppleUpdate() {
        guard appleUpdateOffered, let owner = connection, canReceiveFile(on: owner) else {
            appleUpdateState = .note("Connect to your paired Mac to check for an AppShare update.")
            return
        }
        guard let buildText = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(buildText) else {
            appleUpdateState = .note("Could not read this AppShare build number.")
            return
        }
        let id = UUID().uuidString.lowercased()
        appleUpdateRequest = AppleUpdateRequest(id: id, owner: owner)
        appleUpdateState = .checking
        guard sendFileControl(.appleUpdateCheck(.init(id: id, build: build)), on: owner) else {
            endAppleUpdate("The connection ended. Reconnect and check again.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.appleUpdateRequest?.id == id, case .checking = self.appleUpdateState else { return }
            self.endAppleUpdate("The Mac didn’t answer. Check for an update again.")
        }
    }

    func installAppleUpdate(_ offer: FileTransfer.AppleUpdateOffer) {
        guard case .offered(let current) = appleUpdateState, current == offer,
              let request = appleUpdateRequest else { return }
        guard appleUpdateOffered, canReceiveFile(on: request.owner),
              sendFileControl(.appleUpdateInstall(.init(id: request.id, ticket: offer.ticket)), on: request.owner) else {
            endAppleUpdate("The connection ended. Reconnect and check again.")
            return
        }
        appleUpdateState = .installing
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(300)) { [weak self] in
            guard let self, self.appleUpdateRequest?.id == request.id, case .installing = self.appleUpdateState else { return }
            self.endAppleUpdate("The Mac hasn’t reported an install result. Check iPhone & iPad in AppShare Settings on the Mac.")
        }
    }

    func dismissAppleUpdate() { appleUpdateRequest = nil }

    private func endAppleUpdate(_ note: String) {
        dismissAppleUpdate()
        appleUpdateState = .note(note)
    }

    private func receiveAppleUpdate(_ info: FileTransfer.AppleUpdateInfo, on owner: NWConnection) {
        guard let request = appleUpdateRequest, request.owner === owner, request.id == info.id else { return }
        if let offer = info.offer {
            if case .checking = appleUpdateState { appleUpdateState = .offered(offer) }
        } else if let note = info.note {
            endAppleUpdate(note)
        }
    }

    func openMacTerminal(restoring: Bool = false) {
        guard macTerminal == nil, canOpenViewerTerminal, macTerminalOffered, pairedMacIsCurrent,
              connected, sceneInFront, !appInBackground, goodbye == nil,
              lockWhy == nil, lockShade == nil, macSignIn == nil, let connection,
              macTerminalOfferLock.withLock({ macTerminalOfferOwner == ObjectIdentifier(connection) }) else { return }
        var persistence: MacTerminalPanelSession.Persistence?
        if macTerminalPersistenceOffered {
            guard let pairing = currentMacTerminalPairing else { return }
            do {
                if restoring {
                    guard let scene = macTerminalScene,
                          let saved = try macTerminalSessions.visibleSession(for: pairing, in: scene) else { return }
                    persistence = .init(pairing: pairing, session: saved, reattaching: true, scene: scene)
                } else {
                    let existing = try macTerminalSessions.session(for: pairing)
                    let saved = existing ?? UUID()
                    // Save before sending Start so immediate process death cannot lose the shell ID.
                    try macTerminalSessions.save(saved, for: pairing, visibleScene: macTerminalScene)
                    persistence = .init(pairing: pairing, session: saved, reattaching: existing != nil, scene: macTerminalScene)
                }
            } catch {
                macTerminalNotice = "Couldn’t save the Terminal session on this device."
                return
            }
        } else if restoring {
            return
        }
        macTerminalNotice = nil
        macTerminal = MacTerminalPanelSession(owner: connection, client: self,
                                             resumable: macTerminalResumeOffered, persistence: persistence,
                                             restoring: restoring)
    }

    private var currentMacTerminalPairing: MacTerminalSessionStore.Pairing? {
        guard pairedMacIsCurrent, let id = session?.macID, let mac = savedMac(id) else { return nil }
        return Self.terminalPairing(mac)
    }

    private static func terminalPairing(_ mac: SavedMac) -> MacTerminalSessionStore.Pairing {
        .init(macID: mac.macID, fingerprint: mac.fingerprint, pairedAt: mac.pairedAt)
    }

    func pruneMacTerminalSessions() {
        guard !savedMacsSeeded else { return }
        let trusted = savedMacs.filter { $0.revoked != true && $0.newKey != true }
        try? macTerminalSessions.prune(keeping: trusted.map(Self.terminalPairing))
    }

    func forgetEndedMacTerminal(_ terminal: MacTerminalPanelSession) {
        guard macTerminal === terminal, let persistence = terminal.persistence else { return }
        try? macTerminalSessions.remove(persistence.session, for: persistence.pairing)
    }

    func missingMacTerminal(_ terminal: MacTerminalPanelSession) {
        guard macTerminal === terminal, let persistence = terminal.persistence else { return }
        do {
            try macTerminalSessions.remove(persistence.session, for: persistence.pairing)
            closeMacTerminal(notice: "The saved Terminal session is no longer available.", sendClose: false)
        } catch {
            closeMacTerminal(notice: "Couldn’t update the saved Terminal session.", sendClose: false)
        }
    }

    private func hideMacTerminalIntent() {
        if let saved = macTerminal?.persistence, let scene = saved.scene {
            try? macTerminalSessions.hide(saved.session, for: saved.pairing, in: scene)
        } else if let pairing = currentMacTerminalPairing, let scene = macTerminalScene,
                  let saved = try? macTerminalSessions.visibleSession(for: pairing, in: scene) {
            try? macTerminalSessions.hide(saved, for: pairing, in: scene)
        }
    }

    /// Release the local panel. A negotiated persistent shell remains on the paired Mac.
    func closeMacTerminal(notice: String? = nil, sendClose: Bool = true, preserveVisibility: Bool = false) {
        if !preserveVisibility { hideMacTerminalIntent() }
        finishMacTerminal(notice: notice, command: sendClose ? (macTerminal?.resumable == true ? .detach : .close) : nil)
    }

    func endMacTerminal() {
        guard let terminal = macTerminal, sendMacTerminal(.close, for: terminal) else {
            macTerminalNotice = "Couldn’t send the End Terminal request."
            return
        }
        hideMacTerminalIntent()
        finishMacTerminal(notice: "End Terminal request sent.", command: nil)
    }

    private func finishMacTerminal(notice: String?, command: MacTerminal.Command?) {
        guard let terminal = macTerminal else { return }
        terminal.close(command: command)
        macTerminalOfferLock.withLock { macTerminalWireID = nil }
        macTerminal = nil
        macTerminalNotice = notice
    }

    func sendMacTerminal(_ command: MacTerminal.Command, for terminal: MacTerminalPanelSession) -> Bool {
        guard macTerminal === terminal, connection === terminal.owner,
              let payload = MacTerminal.Frame(id: terminal.id, command: command).encoded() else { return false }
        let message = StreamMessage(kind: .terminalSession, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: payload)
        switch command {
        case .close:
            return macTerminalOfferLock.withLock {
                macTerminalWireID == terminal.id && link.sendOnCurrent(message.serialized(), connection: terminal.owner)
            }
        case .detach:
            guard terminal.resumable else { return false }
            return link.sendOnCurrent(message.serialized(), connection: terminal.owner)
        default:
            break
        }
        if case .input = command, !terminal.ready || terminal.inputSuspended || fileReceiver.export != nil { return false }
        if let persistence = terminal.persistence,
           !macTerminalPersistenceOffered || persistence.pairing != currentMacTerminalPairing { return false }
        guard connected, macTerminalOffered, pairedMacIsCurrent, !appInBackground, goodbye == nil,
              lockWhy == nil, lockShade == nil, macSignIn == nil, sceneInFront else { return false }
        return macTerminalOfferLock.withLock {
            guard macTerminalOfferOwner == ObjectIdentifier(terminal.owner) else { return false }
            if command.opensAttachment {
                guard macTerminalWireID == nil,
                      link.sendOnCurrent(message.serialized(), connection: terminal.owner) else { return false }
                macTerminalWireID = terminal.id
                return true
            }
            guard macTerminalWireID == terminal.id else { return false }
            return link.sendOnCurrent(message.serialized(), connection: terminal.owner)
        }
    }

    private func receiveMacTerminal(_ frame: MacTerminal.Frame, on owner: NWConnection) {
        guard let terminal = macTerminal, terminal.id == frame.id, terminal.owner === owner,
              connection === owner, connected, macTerminalOffered, pairedMacIsCurrent,
              !appInBackground, lockWhy == nil,
              macTerminalOfferLock.withLock({ macTerminalOfferOwner == ObjectIdentifier(owner) }) else { return }
        if let persistence = terminal.persistence, persistence.pairing != currentMacTerminalPairing { return }
        terminal.receive(frame.command)
    }

    /// The session's connection, kept by `link`: read on `queue` (receive loop, sends) and written
    /// on main (connect, disconnect, loss, a move's hand-over), so it is locked there.
    var connection: NWConnection? {
        get { link.connection }
        set { replaceConnection(with: newValue) }
    }

    @discardableResult
    private func replaceConnection(with newValue: NWConnection?) -> Bool {
        let origin = session?.dialPairing
        let authorize = newValue == nil ? nil : origin.map(pairingAuthorization)
        let revokeOwner: (() -> Void)? = newValue == nil ? nil : origin.map { origin in
            { [weak self] in
                guard let self, let next = SavedMacs.revoking(origin, in: self.savedMacs) else { return }
                if origin.embeddedPeerID != nil { EmbeddedNetwork.shared.suppressAutomaticSelection() }
                self.savedMacs = next
                self.storeSavedMacs()
            }
        }
        let removed: (() -> Void)?
        if link.connection !== newValue {
            endBackgroundGrace()
            invalidateQuitSharedApp()
            appleUpdateOffered = false
            if appleUpdateRequest != nil { endAppleUpdate("The update connection ended.") }
            clearMacSignIn()
            usedMacSignInTokens.removeAll()
            closeMacTerminal(preserveVisibility: true)
            fileReceiver.interrupt()
            fileSender.clear()
            hostFileReceiveOffered = false
            macTerminalOffered = false
            macTerminalResumeOffered = false
            macTerminalPersistenceOffered = false
            macTerminalNotice = nil
            backgroundUploadSocket = nil
            removed = fileWireLock.withLock {
                uploadWireOwner = nil
                uploadWireGrant = nil
                uploadWireRevision &+= 1
                fileWireOwner = nil
                fileWireEnded = nil
                return macTerminalOfferLock.withLock {
                    macTerminalOfferOwner = nil
                    return link.setConnection(newValue, authorize: authorize, revokeOwner: revokeOwner)
                }
            }
        } else {
            removed = link.setConnection(newValue, authorize: authorize, revokeOwner: revokeOwner)
        }
        // The retired socket supplied the exact pairing operation. Do not run it under any lock.
        removed?()
        return removed != nil
    }

    private var removalStatus: String { DiscoveryPolicy.HomeCopy.removed(mac: hostName, device: Self.deviceWord) }

    @discardableResult
    private func finishIfOwnerRemoved(_ owner: NWConnection) -> Bool {
        guard link.removalRecorded(on: owner) else { return false }
        finishDisconnect(status: removalStatus)
        return true
    }

    /// Where every message to the Mac goes, in the order sent, also across a move's hand-over from
    /// the direct connection to the network one (SessionLink).
    private let link = SessionLink()
    /// The session's link, for the microphone's packets (StreamClient+Microphone: `sendMicrophone`).
    var sessionLink: SessionLink { link }
    let queue = DispatchQueue(label: "sill.net", qos: .userInteractive)
    private var lastParameterSets: ParameterSets?
    /// The session's last keyframe with the parameter sets it came with (the Mac sends them before
    /// every keyframe): a saved Mac's tile picture, decoded when the session ends (KeyframePicture),
    /// since no snapshot of the screen can take the display layer's video on a device. One frame,
    /// replaced at each keyframe, dropped with the session (`tearDown`). On `queue`.
    /// The last parameter sets as they came (kind 0's payload): the recording compares them. On `queue`.
    private var lastParameterSetsData: Data?
    /// Frames since the session's last keyframe, new parameter sets counting as one: a recording starts from
    /// that keyframe only when it is still the picture (RecordingPolicy.start). On `queue`.
    private var framesSinceKeyframe = 0
    /// The session's latest sound format (kind 43 type 1): a recorder's first. On `queue`.
    var lastAudioFormat: AudioFormat?
    /// The recorder that taps the stream from "1" until its stop (StreamClient+Recording), every frame before
    /// the display sees it. Set and cleared on `queue`.
    var recordingTap: StreamRecorder?
    private var lastKeyframe: (frame: Data, parameterSets: ParameterSets, stamp: Double, arrival: Double)?
    /// Disconnect waits for a keyframe (`freshPictureWait`'s token): the next to come is told to the
    /// main thread. On `queue`.
    private var keyframeWanted: Int?
    /// A locked Mac (docs/locked-mac-plan.md), on `queue`: the last window list said `locked` (the picture
    /// was cleared then), and, after a list that no longer does, the first keyframe ends the cover.
    private var lockListed = false
    /// The last list said another user has the console (the cover, and the picture cleared once).
    private var offConsoleListed = false
    private var unlockWaitsForKeyframe = false

    // Liveness, on `queue` (docs/remote-access-plan.md §7.6). The host answers every ping, so a
    // live connection never goes quiet for long; a dead path used to keep a frozen picture.
    /// When the last bytes came (CACurrentMediaTime): every header and every piece of a payload
    /// (MessageReader, at most 256 KB a read), so a session is live while any byte arrives.
    private var lastReceivedAt = 0.0
    /// The worst round trip of the last second that measured one, ms.
    private var worstRecentRttMs: Double?
    /// A remote connection's path stopped being viable at this time; nil while viable.
    private var unviableSince: Double?
    /// The current connection is a remote one (the viability rule applies).
    private var remoteOnQueue = false
    /// No byte for this long (or four times the worst recent round trip) is a lost connection.
    static let livenessFloor = 6.0
    /// A remote path that is not viable for this long is a lost connection.
    static let viabilityLimit = 3.0
    /// The automatic reconnect's dial of a row that is not ready this long after it started is let
    /// go, and the reconnect looks again (`connect(to:)`), as a connection waiting that long is.
    static let reconnectDialWait = 5.0

    // Measurement, all of it on `queue`: the open window's frames, frame ages and round trips, and
    // the two timers. Dispatch timers on the queue that counts the frames rather than main run loop
    // timers, which stop while a scroll is tracked: the numbers froze, and the next tick then
    // counted several seconds of frames as one ("222 fps").
    private var frameCounter = 0
    private var frameAgeSamples: [Double] = []   // ms, one per frame
    private var rttSamples: [Double] = []        // ms, one per pong
    private var windowOpenedAt = 0.0             // CACurrentMediaTime
    private var windowTimer: DispatchSourceTimer?
    private var pingTimer: DispatchSourceTimer?
    /// Four pings per one-second window, so a report has a median and a max: a single sample either
    /// landed in a stall or did not, and said nothing about the rest of the second.
    private static let pingInterval = 0.25
    /// A day. A sample beyond it is a broken clock, and clamping keeps an infinity away from `Int()`.
    private static let sampleCeilingMs = 86_400_000.0

    // Pointer-move coalescing, all touched on `queue` only.
    private static let moveInterval = 0.008   // 125 Hz ceiling; a Pencil can report at 120+ Hz
    private var pendingMove: (kind: StreamMessageKind, payload: Data)?   // a pointer move, or a Pencil's hover
    private var lastMoveAt = 0.0              // CACurrentMediaTime
    private var moveFlushScheduled = false

    /// DEBUG: saved Macs seeded for this run by `-Sill.savedMacs '<JSON>'`; nothing is written back.
    private(set) var savedMacsSeeded = false
    /// DEBUG: Mac groups seeded for this run by `-Sill.macGroups '<JSON>'`; nothing is written back.
    private(set) var macGroupsSeeded = false

    init() {
        // The hello is built here, on the main thread: it reads UIDevice (the device's name), which
        // the network queue, where connections become ready and send it, must not be first to touch.
        _ = Self.helloPayload
        #if DEBUG
        // Read from the command line itself: the argument domain drops a value that starts like a
        // property list but is not one, and JSON's "[" is such a start.
        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "-" + SavedMacs.defaultsKey), i + 1 < arguments.count {
            savedMacsSeeded = true
            fixtureMacs = SavedMacs.decode(arguments[i + 1])
        }
        if let i = arguments.firstIndex(of: "-" + ConnectionList.groupsKey), i + 1 < arguments.count {
            macGroups = ConnectionList.decodeGroups(arguments[i + 1])
            macGroupsSeeded = true
        } else {
            macGroups = ConnectionList.decodeGroups(UserDefaults.standard.string(forKey: ConnectionList.groupsKey))
        }
        // A bracketed IPv6 address starts so too (`-SillConnect '[::1]:P'`): an address argument
        // the argument domain dropped goes into the registration domain (this run's memory, never
        // saved), where every reader of UserDefaults finds it. Its readers are this client's
        // methods, and statics first touched once it exists, so this runs before any of them.
        for key in ["SillConnect", "SillWiredTest", "SillPairAddress"] {
            guard UserDefaults.standard.object(forKey: key) == nil,
                  let i = arguments.firstIndex(of: "-" + key), i + 1 < arguments.count else { continue }
            UserDefaults.standard.register(defaults: [key: arguments[i + 1]])
        }
        #else
        macGroups = ConnectionList.decodeGroups(UserDefaults.standard.string(forKey: ConnectionList.groupsKey))
        #endif
        syncPreviews(to: connectionStyle)
        NotificationCenter.default.addObserver(forName: Self.pairingsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.fixtureMacs == nil else { return }
            self.objectWillChange.send()
            self.recheckMacSignInTrust()
            self.recheckPairedSessionTrust()
            self.invalidateStaleConnectionLinks()
            self.discoveryChanged()
        }
        // Back from the background: the pings stopped while the app was suspended, which is no loss;
        // and the browsers, whose connection to mDNSResponder iOS may have made defunct meanwhile, are
        // made again (`cameForward`, issue #69).
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.endBackgroundGrace()
            self?.resetLiveness()
            self?.cameForward()
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.appInBackground = true
            self?.retireManualInput()
            self?.reconcileMirrorControl()
            self?.dismissAppleUpdate()
            self?.invalidateQuitSharedApp()
            self?.closeMacTerminal(preserveVisibility: true)
            self?.fileReceiver.interrupt(reason: FileTransfer.CancelReason.background, preservingExport: true)
            self?.fileSender.clear()
            self?.suspendMacSignIn()
            self?.revokeScopedVoice()
            self?.runningChanged()
            self?.beginBackgroundGrace()
        }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, self.appInBackground, self.backgroundGrace != nil else { return }
            if self.backgroundGraceActive, !self.pictureInPictureState.active, self.pictureInPictureEnd == nil {
                self.endSession()
            }
            self.endBackgroundGrace()
        }
        // The clipboard's chip looks when Sill becomes active (StreamClient+Clipboard).
        observeClipboardActivation()
        SharedInboxServer.shared.registerTarget(.init(object: self, isSceneVisible: { [weak self] in self?.sceneInFront == true },
            takesImmediately: { [weak self] in self?.uploadOwner() != nil && self?.fileSender.busy == false },
            lastUsedUptime: { [weak self] in self?.lastPersonInputAt ?? 0 },
            deliver: { [weak self] files, immediate in self?.fileSender.take(files, immediately: immediate) == true }))

        sound.setMuted(soundMuted)
        sound.onRouteMuted = { [weak self] in self?.headphonesOut() }
        // The picture's window going away and coming back (KeyframeRecovery).
        observePictureActivation()
        // A call pausing the microphone (StreamClient+Microphone).
        observeMicrophoneInterruptions()
    }

    // MARK: - The picture's recovery

    /// Sill (or the picture's own window: each Sill window has its own client) going away and coming
    /// back. From init.
    private func observePictureActivation() {
        let center = NotificationCenter.default
        // A scene's notification counts only for this session's window.
        let ours: (Notification) -> Bool = { [weak self] note in
            guard let scene = note.object as? UIScene else { return true }
            return scene === self?.owningViewerScene
        }
        for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, ours(note) else { return }
                // A layer iOS stopped meanwhile is flushed now: a still window sends no frame that
                // would show it. And an ask held back while away goes out.
                let view = self.displayView
                self.queue.async { view.checkLayer("as its window became active") }
                self.considerKeyframeAsk()
                self.completeScopedMicrophoneRequest()
                // The person is at Sill again: the device's own pointer move and viewport held while Picture in
                // Picture showed the picture elsewhere go now (#291), once the scene reads its new state.
                DispatchQueue.main.async {
                    if self.owningViewerScene?.activationState == .foregroundActive {
                        self.recordedViewerSceneActive = true
                    }
                    self.pictureBackInSill()
                }
            }
        }
        for name in [UIApplication.willResignActiveNotification, UIScene.willDeactivateNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, ours(note) else { return }
                self.endScopedSlider(tapScope: self.scopedTapScope, live: self.scopedSliderLive)
                self.viewerSceneChanged(isActive: false)
                self.invalidateQuitSharedApp()
                self.cancelScopedDivider()
                self.suspendMacSignIn()
                self.keyframeRecovery.leftForeground()
                self.keyframeAskWork?.cancel(); self.keyframeAskWork = nil
            }
        }
    }

    /// Whether the picture can be shown now: its own scene is active, or Picture in Picture shows it playing
    /// (PictureInPicturePolicy.pictureWatched, #291). Main thread.
    private var pictureActive: Bool {
        PictureInPicturePolicy.pictureWatched(sceneForegroundActive: sceneInFront, pip: pictureInPictureState)
    }

    var owningViewerScene: UIWindowScene? {
        MacMenuHub.shared.window(for: self)?.windowScene
            ?? macSignIn?.webView?.window?.windowScene ?? displayView.window?.windowScene
    }

    /// The owning scene is known before the first frame mounts the display view. Main thread.
    private var recordedViewerSceneActive = false
    func viewerSceneChanged(isActive: Bool) {
        recordedViewerSceneActive = isActive
        if isActive {
            pictureBackInSill()
        } else {
            retireManualInput()
            reconcileMirrorControl()
        }
    }

    var sceneInFront: Bool {
        if let scene = owningViewerScene {
            return scene.activationState == .foregroundActive
        }
        #if DEBUG
        if mockDiscovery { return UIApplication.shared.applicationState == .active }
        #endif
        return recordedViewerSceneActive
    }

    // MARK: - Picture in Picture (#291)

    /// This device's switch for Picture in Picture (the Settings panel's This iPad group;
    /// docs/picture-in-picture-plan.md): `PictureInPicturePolicy.defaultOn` (off) unless set. The device's
    /// own preference, never sent to the Mac; PictureInPictureHub reads it at each look.
    static let pictureInPictureKey = "Sill.pictureInPicture"
    static let keepInBackgroundKey = "Sill.keepInBackground"
    static var pictureInPictureOn: Bool {
        // `bool(forKey:)`, not `as? Bool`: a launch argument's "1" is a string, which it reads as @AppStorage
        // does, so the switch and the rule always agree.
        let defaults = UserDefaults.standard
        return defaults.object(forKey: pictureInPictureKey) == nil ? PictureInPicturePolicy.defaultOn
            : defaults.bool(forKey: pictureInPictureKey)
    }

    /// This session, as Picture in Picture's offer reads it (PictureInPicturePolicy.qualifies). Main thread.
    var pictureInPictureSession: PictureInPicturePolicy.Session {
        PictureInPicturePolicy.Session(switchOn: !hostScopedWindow && Self.pictureInPictureOn, supported: PictureInPicture.supported,
                                       connected: connected, streaming: active != .none,
                                       pictureCame: videoSize != .zero, covered: lockShade != nil)
    }

    /// The active PiP window belongs to this session until teardown. AVKit's stop may arrive later.
    private var sessionOwnsPictureInPicture = false
    /// A completed PiP stop awaiting the app's foreground notification. Main thread.
    private var pictureInPictureEnd: (connection: NWConnection, work: DispatchWorkItem)?

    /// Picture in Picture's state changed (PictureInPicture): the picture frozen or not, the sound heard or
    /// not, what runs as in the foreground, the keyframe asks for a picture watched again or no longer, and
    /// the device's own pointer move held or let go (PictureInPicturePolicy). Main thread.
    func pictureInPictureChanged(from old: PictureInPicturePolicy.State, to new: PictureInPicturePolicy.State) {
        let ownedPictureInPicture = sessionOwnsPictureInPicture
        if old.active != new.active {
            sessionOwnsPictureInPicture = new.active && connected && !hostScopedWindow
        }
        pictureInPictureState = new
        if new.active { endBackgroundGrace() }
        let frozen = PictureInPicturePolicy.frozen(new)
        let view = displayView
        queue.async { view.setFrozen(frozen) }
        sound.setPictureInPicture(new)
        runningChanged()
        let front = sceneInFront
        let watchedBefore = PictureInPicturePolicy.pictureWatched(sceneForegroundActive: front, pip: old)
        let watchedNow = PictureInPicturePolicy.pictureWatched(sceneForegroundActive: front, pip: new)
        if watchedNow, !watchedBefore {
            // Shown again, in the Picture in Picture window: a layer iOS interrupted as Sill left is flushed and
            // asked for (KeyframeRecovery), as when its window becomes active.
            queue.async { view.checkLayer("as Picture in Picture shows it") }
            considerKeyframeAsk()
        } else if watchedBefore, !watchedNow {
            // Seen nowhere now (paused, or stopped with Sill away): as when its window leaves the foreground.
            keyframeRecovery.leftForeground()
            keyframeAskWork?.cancel(); keyframeAskWork = nil
        }
        pictureBackInSill()
        pictureInPictureEnd?.work.cancel()
        pictureInPictureEnd = nil
        guard ownedPictureInPicture, connected, !hostScopedWindow, let c = connection,
              PictureInPicturePolicy.endsSession(from: old, to: new, appForeground: !appInBackground) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.connected, self.connection === c, !self.hostScopedWindow,
                  PictureInPicturePolicy.endsSession(from: old, to: self.pictureInPictureState,
                                                     appForeground: !self.appInBackground) else {
                self.pictureInPictureEnd = nil
                return
            }
            self.endSession()
        }
        pictureInPictureEnd = (c, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + PictureInPicturePolicy.endSettle, execute: work)
    }

    /// What waited while the picture showed only in Picture in Picture goes, once it no longer does and
    /// Sill's window is in front: the device's own pointer move (`releaseOwedPointerMove`) and the last
    /// viewport the stream screen asked for (`viewportHeld`). Main thread.
    private func pictureBackInSill() {
        guard !appInBackground, sceneInFront else { return }
        reconcileMirrorControl()
        releaseOwedPointerMove()
        if let v = viewportHeld {
            viewportHeld = nil
            sendViewport(v)
        }
        _ = resumeDeferredSource()
    }

    /// The picture shows only in Picture in Picture: it is there and its window is not in front
    /// (PictureInPicturePolicy.onlyInPictureInPicture). Nothing of the device's own goes to the Mac then,
    /// no viewport, and the Mac's copies are not written to this device's clipboard. Main thread.
    var shownOnlyInPictureInPicture: Bool {
        PictureInPicturePolicy.onlyInPictureInPicture(sceneForegroundActive: sceneInFront, pip: pictureInPictureState)
    }

    /// A viewport the stream screen asked for while the picture showed only in Picture in Picture
    /// (`sendViewport`): a layout iOS makes for its snapshots must not resize the Mac's window or restart its
    /// stream. Sent once Sill's window is in front again (`pictureBackInSill`); forgotten with the session.
    /// Main thread.
    var viewportHeld: Viewport?

    /// `appInForeground` from the app's background state and Picture in Picture (PictureInPicturePolicy.running).
    /// Main thread.
    private func runningChanged() {
        let running = PictureInPicturePolicy.running(appForeground: !appInBackground, pip: pictureInPictureState)
        guard running != appInForeground else { return }
        appInForeground = running
        #if DEBUG
        if appInBackground, Self.pictureInPictureOn {
            print("pip: AppShare " + (running ? "runs as in the foreground: Picture in Picture keeps it running" : "is in the background"))
        }
        #endif
    }

    /// Device-generated input waits while the tour is up or this window is away. Main thread.
    private var deviceInputHeld: Bool { inputPaused || appInBackground || !sceneInFront }

    var backgroundGraceActive: Bool {
        guard appInBackground, let grace = backgroundGrace else { return false }
        return connection === grace.connection && currentMacTerminalPairing == grace.pairing
    }

    private func beginBackgroundGrace() {
        guard UserDefaults.standard.bool(forKey: Self.keepInBackgroundKey),
              connected, !hostScopedWindow, let pairing = currentMacTerminalPairing,
              let owner = connection, owner.state == .ready,
              lockWhy == nil, lockShade == nil, macSignIn == nil,
              appInBackground, !pictureInPictureState.active, pictureInPictureEnd == nil,
              UIApplication.shared.isProtectedDataAvailable, backgroundGrace == nil else { return }
        let visit = UUID()
        let id = UIApplication.shared.beginBackgroundTask(withName: "Keep the Mac session") { [weak self] in
            guard let self, self.backgroundGrace?.visit == visit else { return }
            // PiP may have started after the app left. Its existing stop settles and closes its own session.
            if self.backgroundGraceActive, !self.pictureInPictureState.active, self.pictureInPictureEnd == nil {
                self.endSession()
            }
            self.endBackgroundGrace()
        }
        guard id != .invalid else { return }
        backgroundGrace = (id, visit, owner, pairing)
        queue.async { [weak self] in self?.pendingMove = nil }
    }

    private func endBackgroundGrace() {
        guard let grace = backgroundGrace else { return }
        backgroundGrace = nil
        UIApplication.shared.endBackgroundTask(grace.id)
    }

    deinit {
        fileSceneObservers.forEach(NotificationCenter.default.removeObserver)
        if let id = backgroundGrace?.id {
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(id) }
        }
    }

    /// Asks the Mac for one keyframe (kind 44) when KeyframeRecovery says one is owed and due, and looks
    /// again when an ask the spacing holds back is due, or when the keyframe of an ask that is out is
    /// overdue (`answerWait`: 4 s, or four of the worst round trips), so it can ask again. Never a pick
    /// of the source again, which would restart every device's stream and, in regular mode, raise the
    /// window on the Mac. A Mac from before kind 44 skips every ask, and the picture waits for the
    /// stream's next keyframe, as it did. Main thread.
    private func considerKeyframeAsk() {
        keyframeAskWork?.cancel(); keyframeAskWork = nil
        let now = ProcessInfo.processInfo.systemUptime
        let wait = KeyframeRecovery.answerWait(worstRttMs: lastRttMaxMs)
        let wasOut = keyframeRecovery.asked
        let decision = keyframeRecovery.consider(now: now, active: pictureActive, streaming: active != .none, wait: wait)
        #if DEBUG
        // An ask that was out and is owed again (it goes now, or waits for the spacing): no keyframe came.
        var unanswered = false
        if wasOut { switch decision { case .askNow, .askAt: unanswered = true; case .nothing, .keyframeDue: break } }
        let why = unanswered ? "no keyframe \(String(format: "%.1f", wait)) s after the last ask" : "the picture was interrupted"
        #endif
        switch decision {
        case .nothing:
            break
        case .askNow:
            sendKeyframeRequest()
            lookAtKeyframeRecovery(at: now + wait, from: now)
            #if DEBUG
            print("keyframe: \(why); asked the Mac for a keyframe (spacing \(Int(keyframeRecovery.spacingNow)) s)")
            #endif
        case .askAt(let at):
            lookAtKeyframeRecovery(at: at, from: now)
            #if DEBUG
            print("keyframe: \(why); the ask waits \(String(format: "%.1f", at - now)) s for the spacing")
            #endif
        case .keyframeDue(let at):
            lookAtKeyframeRecovery(at: at, from: now)
        }
    }

    /// `considerKeyframeAsk` again at `at` (uptime seconds). Main thread.
    private func lookAtKeyframeRecovery(at: TimeInterval, from now: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.considerKeyframeAsk() }
        keyframeAskWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at - now), execute: work)
    }

    /// Kind 44, noted as this connection's last ask (`lastKeyframeAskAt`) for the recording's spacing: the Mac
    /// takes one a second and drops the rest. Main thread.
    func sendKeyframeRequest() {
        send(.keyframeRequest, payload: Data())
        lastKeyframeAskAt = ProcessInfo.processInfo.systemUptime
    }

    /// While the picture recovery's ask is out and its interruption open: when its keyframe stops being due (its
    /// ask plus `answerWait`), so a recording's ask waits for it (RecordingPolicy.keyframeAsk); nil otherwise.
    /// Main thread.
    var recoveryAskDueUntil: TimeInterval? {
        guard keyframeRecovery.open, keyframeRecovery.asked, let last = keyframeRecovery.lastAsk else { return nil }
        return last + KeyframeRecovery.answerWait(worstRttMs: lastRttMaxMs)
    }

    /// The recovery's last ask (systemUptime), which an awaited recording ask counts from. Main thread.
    var recoveryLastAsk: TimeInterval? { keyframeRecovery.lastAsk }

    /// How long an ask waits for its keyframe on this link (KeyframeRecovery.answerWait). Main thread.
    var keyframeAnswerWait: TimeInterval { KeyframeRecovery.answerWait(worstRttMs: lastRttMaxMs) }

    /// "1": `rec` taps the stream from here on, the session's newest parameter sets, last keyframe and sound
    /// format first. On `queue`.
    func installRecordingTap(_ rec: StreamRecorder) {
        rec.begin(sets: lastParameterSetsData, lastKeyframe: keptKeyframe(), audioFormat: lastAudioFormat)
        recordingTap = rec
    }

    /// The light, now: where the movie starts (StreamRecorder.light). On `queue`.
    func recordingLight(_ rec: StreamRecorder) -> RecordingPolicy.StartPoint {
        rec.light(arrival: CACurrentMediaTime(), lastKeyframe: keptKeyframe(), framesSinceKeyframe: framesSinceKeyframe)
    }

    /// The session's last keyframe as the recorder takes it. On `queue`.
    private func keptKeyframe() -> StreamRecorder.Frame? {
        lastKeyframe.map { StreamRecorder.Frame(id: -1, data: $0.frame, stamp: $0.stamp, arrival: $0.arrival, isKeyframe: true) }
    }

    /// Starts the network browser, once; from then on it is only made again (`rebuildBrowser`). The
    /// nearby one follows the policy (`updateDiscovery`).
    func startBrowsing() {
        guard !browsing else { return }
        browsing = true
        searchingSince = ProcessInfo.processInfo.systemUptime
        startPathMonitor()
        makeBrowser(.network)
        discoveryChanged()
    }

    /// Makes `kind`'s browser and starts it. The network one never peer-to-peer: includePeerToPeer stays
    /// at its default, false. A peer-to-peer browse makes the kernel bring AWDL up, which takes the radio
    /// off its Wi-Fi channel up to ~100 ms twice a second (CLAUDE.md, trackpad stutter), and on a shared
    /// network AWDL carries nothing of Sill's. Direct Wireless Connection is the Mac's opt-in for that
    /// route: the nearby browser, for a Mac whose Direct Wireless Connection is on and that shares no
    /// network with this device, started and stopped by `updateDiscovery` only. Each browser's results
    /// and state reach main, and only while it is still that kind's browser. Main thread.
    private func makeBrowser(_ kind: BrowserKind) {
        let params = NWParameters()
        if kind == .nearby { params.includePeerToPeer = true }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: params)
        let key = browserKey(kind)
        browsersMade += 1
        let number = browsersMade
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            DispatchQueue.main.async {
                guard let self, let browser, self[keyPath: key] === browser else { return }
                self[keyPath: self.lifeKey(kind)].fresh = results.map { Listing(result: $0, browser: number) }
                self.showResults(kind)
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            DispatchQueue.main.async {
                guard let self, let browser, self[keyPath: key] === browser else { return }
                self.browserChanged(kind, state)
            }
        }
        self[keyPath: lifeKey(kind)].startedAt = ProcessInfo.processInfo.systemUptime
        browser.start(queue: queue)
        self[keyPath: key] = browser
        #if DEBUG
        self[keyPath: lifeKey(kind)].made += 1
        if kind == .network, self[keyPath: lifeKey(kind)].made <= Self.browserFailCount {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak browser] in
                guard let self, let browser, self.networkBrowser === browser else { return }
                print("browser: -SillBrowserFail: the network browser reported failed (-65569), as a suspended app's is")
                self.browserChanged(.network, .failed(.dns(DNSServiceErrorType(kDNSServiceErr_DefunctConnection))))
            }
        }
        #endif
    }

    private func browserKey(_ kind: BrowserKind) -> ReferenceWritableKeyPath<StreamClient, NWBrowser?> {
        kind == .network ? \.networkBrowser : \.nearbyBrowser
    }
    private func lifeKey(_ kind: BrowserKind) -> ReferenceWritableKeyPath<StreamClient, BrowserLife> {
        kind == .network ? \.networkLife : \.nearbyLife
    }
    private func resultsKey(_ kind: BrowserKind) -> ReferenceWritableKeyPath<StreamClient, [Listing]> {
        kind == .network ? \.networkResults : \.nearbyResults
    }

    /// What `kind`'s rows are read from now (DiscoveryPolicy.browserResults), and the look that follows
    /// (`discoveryChanged`): its browser's own results, with those of the one it replaced beside them
    /// while it settles. Main thread.
    private func showResults(_ kind: BrowserKind) {
        let key = lifeKey(kind)
        let now = ProcessInfo.processInfo.systemUptime
        let life = self[keyPath: key]
        self[keyPath: resultsKey(kind)] = DiscoveryPolicy.browserResults(kept: life.kept, fresh: life.fresh, name: { Self.serviceName(of: $0.result) },
                                                                         settleEnds: life.settleEnds, now: now)
        if let ends = life.settleEnds, now >= ends {
            self[keyPath: key].kept = []
            self[keyPath: key].settleEnds = nil
            #if DEBUG
            print("browser: the new \(kind.rawValue) browser has settled: \(life.fresh.map { Self.serviceName(of: $0.result) }.sorted())")
            #endif
        }
        discoveryChanged()
    }

    /// Back from the background (issue #69): the network browser is made again, and the nearby one if it runs
    /// (DiscoveryPolicy.rebuildBrowser: iOS may have made their connection to mDNSResponder defunct while the
    /// app was suspended, and said nothing yet), and the automatic reconnect's count of dials starts again:
    /// the person is back, so a listed row is dialled at once. Only after the app was seen going to the
    /// background with nothing keeping it running: a stay that Picture in Picture covered throughout is none
    /// (`appInForeground` stayed true, #291). Main thread.
    private func cameForward() {
        let wasInBackground = !appInForeground
        appInBackground = false
        runningChanged()
        pictureInPictureEnd?.work.cancel()
        pictureInPictureEnd = nil
        if var r = reconnect, r.waitsForForeground {
            r.waitsForForeground = false
            r.lostAt = ProcessInfo.processInfo.systemUptime
            r.pathAtLoss = pathSignature
            reconnect = r
            scheduleReconnectRetry()
        }
        guard browsing, wasInBackground else { return }
        rebuildIfDue(.network, cameForward: true)
        if nearbyBrowser != nil { rebuildIfDue(.nearby, cameForward: true) }
        if var r = reconnect {
            r.rowDials = 0
            r.lastRowDialAt = nil
            reconnect = r
        }
        discoveryChanged()
    }

    /// A browser's state. A failed one, of either kind, is made again after DiscoveryPolicy's back-off
    /// (`browserFailed`). The network browser's Local Network rule: access denied shows as waiting with
    /// PolicyDenied (TN3179), at launch or after Don't Allow, and every Bonjour browse is refused then,
    /// the nearby one too: the status says what to do instead of the hint, whose advice about the
    /// network would be wrong. The browser becomes ready once Settings allows it. Main thread.
    private func browserChanged(_ kind: BrowserKind, _ state: NWBrowser.State) {
        if case .failed(let e) = state {
            if kind == .network, localNetworkAccess == .ready { localNetworkAccess = .checking }
            browserFailed(kind, e)
            return
        }
        guard kind == .network else { return }
        switch state {
        case .waiting(let e):
            if case .dns(let code) = e, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                if !localNetworkDenied {
                    localNetworkAccess = .denied
                    updateDiscovery()
                }
            } else if localNetworkAccess == .ready {
                localNetworkAccess = .checking
            }
        case .ready:
            let recovered = localNetworkDenied
            if localNetworkAccess != .ready { localNetworkAccess = .ready }
            if recovered {
                searchingSince = ProcessInfo.processInfo.systemUptime
                updateDiscovery()
            }
        default:
            break
        }
    }

    /// `kind`'s browser failed (the connection iOS made defunct, -65569, or anything else). It is
    /// cancelled (Network.framework releases a failed browser only then) but stays `kind`'s until the
    /// new one replaces it, so the nearby search still counts as running and the rows stay as they
    /// were; the new one comes after DiscoveryPolicy's back-off, in the foreground. The status line is
    /// left alone: before, it said "Browse failed: …" and nothing ever made the browser again. Main
    /// thread.
    private func browserFailed(_ kind: BrowserKind, _ error: NWError) {
        let key = lifeKey(kind)
        guard self[keyPath: key].failedAt == nil else { return }   // waiting to be made again already
        let now = ProcessInfo.processInfo.systemUptime
        let failures = DiscoveryPolicy.browserFailures(previous: self[keyPath: key].failures, startedAt: self[keyPath: key].startedAt, now: now)
        self[keyPath: key].failures = failures
        self[keyPath: key].failedAt = now
        // Until the new one comes, the rows stay as they are now: a settle still running for this
        // browser (it was made again moments ago) does not end while it waits, and a result it still
        // delivers only joins them.
        self[keyPath: key].settleWork?.cancel()
        self[keyPath: key].settleWork = nil
        self[keyPath: key].kept = self[keyPath: resultsKey(kind)]
        self[keyPath: key].fresh = []
        self[keyPath: key].settleEnds = .infinity
        self[keyPath: browserKey(kind)]?.cancel()
        #if DEBUG
        let wait = DiscoveryPolicy.browserRetryDelay(afterFailures: failures)
        print("browser: the \(kind.rawValue) browser failed (\(error)); making it again in \(Int(wait)) s"
              + (appInForeground ? "" : ", once back in the foreground"))
        #endif
        rebuildIfDue(kind, cameForward: false)
    }

    /// Makes `kind`'s browser again now when DiscoveryPolicy.rebuildBrowser says so, or looks again
    /// when it says to. Main thread.
    private func rebuildIfDue(_ kind: BrowserKind, cameForward: Bool) {
        let key = lifeKey(kind)
        self[keyPath: key].rebuildWork?.cancel()
        self[keyPath: key].rebuildWork = nil
        let now = ProcessInfo.processInfo.systemUptime
        let life = self[keyPath: key]
        let due = DiscoveryPolicy.rebuildBrowser(failedAt: life.failedAt, failures: life.failures, cameForward: cameForward,
                                                foreground: appInForeground, now: now)
        if due.rebuild {
            rebuildBrowser(kind, cameForward: cameForward)
        } else if let at = due.recheckAt {
            let work = DispatchWorkItem { [weak self] in self?.rebuildIfDue(kind, cameForward: false) }
            self[keyPath: key].rebuildWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, at - now), execute: work)
        }
    }

    /// `kind`'s browser, made again: the rows' results so far kept beside the new one's until it
    /// settles (DiscoveryPolicy.rebuildSettle), so a Mac that stays listed never leaves them and its
    /// sightings keep their times. The return from the background starts the count of failures again.
    /// Main thread.
    private func rebuildBrowser(_ kind: BrowserKind, cameForward: Bool) {
        let key = lifeKey(kind)
        var life = self[keyPath: key]
        let why = cameForward ? "back from the background"
            : "after \(life.failures) failure\(life.failures == 1 ? "" : "s") in a row"
        life.rebuildWork?.cancel()
        life.rebuildWork = nil
        life.settleWork?.cancel()
        life.kept = self[keyPath: resultsKey(kind)]
        life.fresh = []
        life.settleEnds = ProcessInfo.processInfo.systemUptime + DiscoveryPolicy.rebuildSettle
        life.failedAt = nil
        if cameForward { life.failures = 0 }
        let settle = DispatchWorkItem { [weak self] in self?.showResults(kind) }
        life.settleWork = settle
        self[keyPath: key] = life
        self[keyPath: browserKey(kind)]?.cancel()
        self[keyPath: browserKey(kind)] = nil
        makeBrowser(kind)
        DispatchQueue.main.asyncAfter(deadline: .now() + DiscoveryPolicy.rebuildSettle, execute: settle)
        #if DEBUG
        print("browser: rebuilt the \(kind.rawValue) browser (\(why)); \(life.kept.map { Self.serviceName(of: $0.result) }.sorted()) kept beside it for "
              + "\(Int(DiscoveryPolicy.rebuildSettle)) s")
        #endif
    }

    /// Stops the nearby browser and forgets its life (`updateDiscovery`). Main thread.
    private func stopNearbyBrowser() {
        nearbyBrowser?.cancel()
        nearbyBrowser = nil
        nearbyResults = []
        nearbyLife.rebuildWork?.cancel()
        nearbyLife.settleWork?.cancel()
        nearbyLife = BrowserLife()
    }

    /// A browser's results changed, or what the policy reads did (the saved Macs, the network's
    /// 3 s mark). Main thread.
    func discoveryChanged() {
        recomputeMacs()
        updateDiscovery()
        continueConnectionLink()
        reconnectIfListed()
        moveToNetworkIfListed()
        followBestPath()
        moveHomeIfListed()
    }

    /// The rows, each with the endpoint of the browser that listed it: a network row always the
    /// network browser's, so at home a Mac is never reached over AWDL. Each row's word comes from
    /// the interfaces that same browser saw its Mac on (DiscoveryPolicy.method), and so does the
    /// wired interface a "Wired" row is dialled on (DiscoveryPolicy.dialInterface): a browser reports
    /// one result per Mac with every interface it is seen on, and reports it again when one comes
    /// or goes, so plugging the cable in or out changes both. The same results say which paths the
    /// session's Mac is on (DiscoveryPolicy.pathSightings), which `followBestPath` follows. A row
    /// whose TXT tag this device resolves is that saved Mac, whatever its Bonjour name; a result
    /// without a tag is no saved Mac (an older host, or briefly during a re-registration: the
    /// reconnect still finds it by the Bonjour name last used with it). A result without a TXT
    /// record at all is read with the last one it carried while its browser has listed it
    /// (DiscoveryPolicy.rowRecords): with the USB cable pulled, iPadOS listed the Mac on its other
    /// interfaces with none, and its row read "Update Sill" (2026-10-27). A browser made again starts
    /// afresh: a name it lists is read with what it delivers itself. Then a Remote row for each
    /// saved Mac neither browser lists, once the network has had its 3 s. Each row also carries its
    /// home door, from its TXT record's `p`, and the word that follows from it and from what this
    /// device knows of that Mac (DiscoveryPolicy.rowWord: "Not paired", "Update Sill"…); a saved Mac
    /// seen with `p` is remembered as one whose door speaks TLS (`homeTLS`, docs/home-pairing-plan.md
    /// §7.3). Main thread.
    func recomputeMacs() {
        #if DEBUG
        if mockDiscovery { return }
        #endif
        // Each result's interfaces twice, as NWInterface, to dial on, and as the policy spells them,
        // its key (the browser that delivered it, its name and domain: DiscoveryPolicy.RowRecordKey)
        // and its TXT record (its tag, which names a saved Mac, and its home door, `p`), nil when it
        // carries none. The DEBUG test rows, which no browser lists (browser 0), carry a record of their
        // own making, no tag and the door they stand for, so a kept record never changes them; `stands`
        // is their saved Mac: the one a `-SillConnect` address counts as, and the remote session's for
        // `-SillMoveHomeTest`'s row.
        typealias Seen = (name: String, endpoint: NWEndpoint, interfaces: [NWInterface], policy: [DiscoveryPolicy.Interface],
                          key: DiscoveryPolicy.RowRecordKey, record: DiscoveryPolicy.RowRecord?, stands: String?)
        func seen(_ listing: Listing) -> Seen {
            let r = listing.result, name = Self.serviceName(of: r)
            return (name, r.endpoint, Array(r.interfaces), r.interfaces.map(Self.policyInterface),
                    DiscoveryPolicy.RowRecordKey(browser: listing.browser, name: name, domain: Self.serviceDomain(of: r)), Self.record(of: r), nil)
        }
        var network: [Seen] = networkResults.map(seen)
        #if DEBUG
        // The move and path tests' rows are the -SillConnect address's Mac: with `-SillHomeDoor`, the
        // one saved Mac when exactly one is saved (docs/home-pairing-plan.md §7.9).
        let stands = Self.testHomeDoor != .plain && savedMacs.count == 1 ? savedMacs[0].macID : nil
        let testKey = { (name: String) in DiscoveryPolicy.RowRecordKey(browser: 0, name: name, domain: "local.") }
        network += testNetworkRows.map {
            ($0.name, $0.endpoint, [], [], testKey($0.name), DiscoveryPolicy.RowRecord(tag: nil, door: Self.testHomeDoor), stands)
        }
        // The move home test's row is the remote session's saved Mac at a home door that speaks TLS
        // (`-SillMoveHomeTest`: its host runs --pairing, as Sill.app's home door does).
        network += testHomeRows.map {
            ($0.name, $0.endpoint, [], [], testKey($0.name), DiscoveryPolicy.RowRecord(tag: nil, door: .pairingRequired), $0.macID)
        }
        if let row = pathTest?.row {
            network.append((row.name, row.endpoint, [], row.interfaces, testKey(row.name), DiscoveryPolicy.RowRecord(tag: nil, door: Self.testHomeDoor),
                            stands))
        }
        #endif
        let nearby: [Seen] = nearbyResults.map(seen)
        let rows = DiscoveryPolicy.rows(network: network.map(\.name), nearby: nearby.map { ($0.name, $0.policy.map(\.name)) })
        let now = ProcessInfo.processInfo.systemUptime
        directSince = DiscoveryPolicy.directSince(directSince, rows: rows, now: now)
        sightings = DiscoveryPolicy.sightings(sightings, listed: Set(network.map(\.name)), now: now)
        paths = DiscoveryPolicy.pathSightings(paths, network: network.map { ($0.name, $0.policy) }, now: now)
        // The record each result is read with: its own, else the last one it carried while its browser
        // listed it (DiscoveryPolicy.rowRecords; by browser, so one made again starts afresh). A row is
        // read with the record of the result it is built from, its name's first.
        rowRecordMemory = DiscoveryPolicy.rowRecords(rowRecordMemory, listed: (network + nearby).map { ($0.key, $0.record) })
        let records = rowRecordMemory
        let record = { (row: (name: String, direct: Bool)) in (row.direct ? nearby : network).first { $0.name == row.name }.flatMap { records[$0.key] } }
        // A saved Mac seen with `p` has a door that speaks TLS: remembered first, so a row of it
        // without `p` (a replayed tag, or an older Sill.app put back) reads "Update Sill" at once.
        let seenTLS = Set(rows.compactMap(record).filter { $0.door != .plain }.compactMap { SavedMacs.recognize(tag: $0.tag, in: savedMacs) })
        if let marked = SavedMacs.seenOverTLS(seenTLS, in: savedMacs) {
            savedMacs = marked
            storeSavedMacs()
            #if DEBUG
            print("home: \(seenTLS.sorted()) seen with p: never dialed plain again")
            #endif
        }
        // This device's own addresses: whether a Wired row's interface carries only link-local ones
        // (the USB cable to the Mac) or a network's (a USB Ethernet adapter), for its word.
        let own = Self.ownAddresses()
        // The saved Macs by the Bonjour name each was last reached under, most recently used first:
        // a row whose tag names none of them is the one of its name (DiscoveryPolicy.rowMac).
        let byName = savedMacs.sorted { ($0.lastConnectedAt ?? $0.pairedAt) > ($1.lastConnectedAt ?? $1.pairedAt) }
            .map { (macID: $0.macID, bonjourName: $0.bonjourName) }
        var next = rows.compactMap { row -> FoundMac? in
            guard let seen = (row.direct ? nearby : network).first(where: { $0.name == row.name }) else { return nil }
            let wired = DiscoveryPolicy.dialInterface(direct: row.direct, interfaces: seen.policy)
            let wifi = DiscoveryPolicy.wifiInterface(direct: row.direct, interfaces: seen.policy)
            let read = records[seen.key]
            let macID = SavedMacs.recognize(tag: read?.tag, in: savedMacs) ?? seen.stands
            let carriesTag = !(read?.tag ?? "").isEmpty
            let named = DiscoveryPolicy.rowMac(tagged: macID, carriesTag: carriesTag, name: row.name, saved: byName)
            let savedByName = named?.tagNamed == false ? named?.macID : nil
            let saved = named.flatMap { n in savedMacs.first { $0.macID == n.macID } }
            // A tag that names no saved Mac under a saved Mac's name: a Mac set up again (a new key),
            // or a look-alike; either way a tap asks, whatever its `p` (DiscoveryPolicy.rowDoor).
            let door = DiscoveryPolicy.rowDoor(read?.door ?? .plain, otherTagUnderSavedName: DiscoveryPolicy.otherTagUnderSavedName(
                tagged: macID, carriesTag: carriesTag, name: row.name, saved: byName))
            let method = DiscoveryPolicy.method(direct: row.direct, interfaces: seen.policy)
            let word = DiscoveryPolicy.rowWord(door: door, saved: saved != nil, revoked: saved?.revoked == true,
                                               homeTLS: saved?.homeTLS == true, debug: Self.debugBuild, method: method,
                                               cable: wired.map { DiscoveryPolicy.carriesOnlyLinkLocal($0, own: own) } ?? false,
                                               newKey: saved?.newKey == true)
            return FoundMac(name: row.name, endpoint: seen.endpoint, route: row.direct ? .direct : .network,
                            macID: macID, savedByName: savedByName, carriesTag: carriesTag, method: method,
                            wired: wired.flatMap { name in seen.interfaces.first { $0.name == name } },
                            wifi: wifi.flatMap { name in seen.interfaces.first { $0.name == name } },
                            door: door, homeWord: word,
                            linkInterface: seen.interfaces.first { $0.type == .wifi || $0.type == .wiredEthernet })
        }
        for mac in next where mac.route == .network && paths.wifi[mac.name] != nil { lastWifiRow[mac.name] = mac }
        // The moment a saved Mac's network row goes is what holds back its remote dial; the last
        // look while it was listed can be the connect, hours before the loss.
        let networkIDs = Set(next.filter { $0.route == .network }.compactMap(\.macID))
        savedSightings = DiscoveryPolicy.sightings(savedSightings, listed: networkIDs, now: now)
        let names = SavedMacs.displayNames(savedMacs)
        let saved = SavedMacs.remoteOrder(savedMacs).filter { $0.embeddedPeerID == nil }
            .map { (macID: $0.macID, name: names[$0.macID] ?? $0.name) }
        let remote = DiscoveryPolicy.remoteRows(saved: saved, listedIDs: Set(next.compactMap(\.macID)), now: now,
                                                searchingSince: searchingSince, localNetworkDenied: localNetworkDenied)
        next += remote.map { FoundMac(name: $0.name, endpoint: nil, route: .remote, macID: $0.macID) }
        guard next != macs else { return }
        #if DEBUG
        // What each row's word was read from, to check it on a device (the cable in and out): its
        // interfaces, its door and, when its result carries no TXT record, whether the row keeps the
        // last one that result carried (DiscoveryPolicy.rowRecords).
        for mac in next where mac.route != .remote {
            let seen = (mac.direct ? nearby : network).first { $0.name == mac.name }
            let named = seen.map { s in s.interfaces.isEmpty ? s.policy.map { "\($0.name) (\($0.type))" } : s.interfaces.map { "\($0.name) (\($0.type))" } } ?? []
            let word = mac.homeWord == .method(mac.method) ? "" : ", \(mac.homeWord.word ?? "no word")"
            let door = mac.door == .plain ? (word.isEmpty ? "" : " (no p\(word))") : " (p=\(mac.door == .open ? "0" : "1")\(word))"
            let byName = mac.savedByName.map { " (saved Mac \($0) by its name alone)" } ?? ""
            let kept = seen == nil || seen?.record != nil ? ""
                : seen.flatMap({ records[$0.key] }) == nil ? " (no TXT record)" : " (TXT record kept: this result carries none)"
            print("discovery: \(mac.name): \(mac.method?.word ?? "no word"), seen on \(named.joined(separator: ", "))\(byName)\(door)\(kept)")
        }
        #endif
        macs = next
        #if DEBUG
        if let prefix = pendingTapRow, let mac = macs.first(where: { $0.route != .remote && $0.name.hasPrefix(prefix) }) {
            pendingTapRow = nil
            print("harness: tapping \(mac.name)")
            DispatchQueue.main.async { self.connect(to: mac) }
        }
        #endif
    }

    /// An interface as DiscoveryPolicy spells it, case for case.
    static func policyInterface(_ interface: NWInterface) -> DiscoveryPolicy.Interface {
        let type: DiscoveryPolicy.Interface.Kind
        switch interface.type {
        case .wifi: type = .wifi
        case .wiredEthernet: type = .wiredEthernet
        case .cellular: type = .cellular
        case .loopback: type = .loopback
        case .other: type = .other
        @unknown default: type = .other   // a type newer than this code: no word rather than a wrong one
        }
        return DiscoveryPolicy.Interface(name: interface.name, type: type)
    }

    /// Runs the policy on what is known now: starts or stops the nearby browser, shows the hint,
    /// keeps an idle status line in step, and looks again at the network's 3 s mark. Main thread.
    func updateDiscovery() {
        #if DEBUG
        if mockDiscovery { return }
        #endif
        let now = ProcessInfo.processInfo.systemUptime
        let out = DiscoveryPolicy.decide(DiscoveryPolicy.Input(
            now: now, connected: connected, onNetwork: Set(networkResults.map { Self.serviceName(of: $0.result) }),
            remembered: Set(directWirelessMacs), searchingSince: searchingSince, askedNearby: askedNearby,
            nearbyRunning: nearbyBrowser != nil, listed: macs.count, localNetworkDenied: localNetworkDenied))
        if out.browseNearby, nearbyBrowser == nil {
            nearbyLife = BrowserLife()
            makeBrowser(.nearby)
            #if DEBUG
            print("discovery: nearby search on")
            #endif
        } else if !out.browseNearby, nearbyBrowser != nil {
            stopNearbyBrowser()
            recomputeMacs()
            #if DEBUG
            print("discovery: nearby search off")
            #endif
        }
        if searchingNearby != out.browseNearby { searchingNearby = out.browseNearby }
        if showsNearbyHint != out.showHint { showsNearbyHint = out.showHint }
        // "…and nearby" while the nearby search runs, but not under the hint: the line in Search
        // Nearby's place says it there (ConnectScreen), and the status would only repeat it.
        if [Self.lookingOnNetwork, Self.lookingNearby, Self.allowLocalNetwork].contains(status) {
            let idle = localNetworkDenied ? Self.allowLocalNetwork
                : (out.browseNearby && !out.showHint ? Self.lookingNearby : Self.lookingOnNetwork)
            if status != idle { status = idle }
        }
        discoveryRecheck?.cancel()
        discoveryRecheck = nil
        if let at = out.recheckAt {
            // The whole look, not only the policy: the Remote rows appear at the same mark.
            let work = DispatchWorkItem { [weak self] in self?.discoveryChanged() }
            discoveryRecheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, at - now), execute: work)
        }
    }

    /// The connect screen's Search Nearby: also look over peer-to-peer Wi-Fi until a connection is
    /// ready. Main thread.
    func searchNearby() {
        askedNearby = true
        #if DEBUG
        if mockDiscovery {
            // The button shows only under the hint, where updateDiscovery leaves the status alone.
            searchingNearby = true
            return
        }
        #endif
        updateDiscovery()
    }

    /// What the status line calls the Mac we are connected to (or were, if it dropped): its Bonjour
    /// name, its saved name, or the address dialed.
    var hostName = "Mac"

    static func serviceName(of result: NWBrowser.Result) -> String {
        if case .service(let name, _, _, _) = result.endpoint { return name }
        return "\(result.endpoint)"
    }

    /// A result's Bonjour domain ("local."), or "" when its endpoint is not a service.
    static func serviceDomain(of result: NWBrowser.Result) -> String {
        if case .service(_, _, let domain, _) = result.endpoint { return domain }
        return ""
    }

    /// A row of the connect screen. Only a Direct row is connected with peer-to-peer allowed; a row
    /// that says "Wired" is dialled over its wired interface first (`wiredDial`); a Remote row dials
    /// the saved Mac's addresses through the remote door. At home the row's door decides the rest
    /// (`dial`): a pinned session, the ask, a session on an open door, a plain one, or nothing.
    func connect(to mac: FoundMac) {
        pendingConnectionLink = nil
        #if DEBUG
        if mockDiscovery {
            switch mac.route {
            case .direct: status = "Connecting to \(mac.name) directly…"
            case .remote: status = "Connecting to \(mac.name) remotely…"
            case .network: status = "Connecting to \(mac.name)…"
            }
            return
        }
        #endif
        EmbeddedNetwork.shared.skipAutomaticSelection()
        reconnect = nil      // a tap starts afresh
        cancelHomeAsk()      // …and so does an ask still under way
        if mac.route == .remote, let id = mac.macID {
            dialSaved(id, why: .tap)
            return
        }
        // As strict as the automatic reconnect: a row named like a saved Mac, without a tag of a
        // saved Mac's, is dialed as that Mac, pinned to its key (FoundMac.savedByName).
        dial(mac, macID: mac.savedID, tap: true)
    }

    /// A network or Direct row's dial, a tap's or the automatic reconnect's (which keeps its
    /// `reconnect` until the connection is ready), by the row's home door and what this device knows
    /// of its Mac (DiscoveryPolicy.homeDial, docs/home-pairing-plan.md §7.4): a saved Mac's session
    /// pinned to its key; an unsaved Mac's on an open door with any key; the ask (a tap's only) for
    /// a Mac that requires pairing or removed this device; a plain one to a plain door (a DEBUG
    /// build, a Mac never seen with `p`); nothing for a Mac whose Sill is too old for this build.
    /// `macID`: the saved Mac it is (its tag's, or the reconnect's by Bonjour name). `seen`: the
    /// reconnect's, the key its lost session saw (Reconnect.openKey), which its dial of an unsaved
    /// Mac on an open door pins (DiscoveryPolicy.reconnectTrust); a tap takes any key there. True
    /// when it dialed something. Main thread.
    @discardableResult
    func dial(_ mac: FoundMac, macID: String?, tap: Bool, seen: Data? = nil) -> Bool {
        let saved = macID.flatMap { savedMac($0) }
        let decision = homeDecision(mac, macID: macID, tap: tap)
        switch decision {
        case .updateSill:
            status = DiscoveryPolicy.updateSillStatus(mac: mac.name)
            return false
        case .waitForTap:
            return false
        case .ask(let pinned):
            ask(mac, savedID: pinned ? saved?.macID : nil, tagNamed: mac.macID != nil,
                replaces: saved?.newKey == true ? saved?.macID : nil)
            return true
        case .pinned, .anyKey, .plain:
            // A tap takes any key at an open door; the automatic reconnect pins the key its lost session saw.
            let wanted = tap ? DiscoveryPolicy.sessionTrust(decision, savedPin: saved?.fingerprintData)
                             : DiscoveryPolicy.reconnectTrust(decision, savedPin: saved?.fingerprintData, seen: seen)
            guard let trust = wanted else { return false }
            return dialRow(mac, macID: saved?.macID, trust: trust, tagNamed: mac.macID != nil, tap: tap)
        }
    }

    /// DiscoveryPolicy.homeDial for a row, from what this device knows of its Mac (`macID`).
    func homeDecision(_ mac: FoundMac, macID: String?, tap: Bool) -> DiscoveryPolicy.HomeDial {
        let saved = macID.flatMap { savedMac($0) }
        return DiscoveryPolicy.homeDial(door: mac.door, saved: saved != nil, revoked: saved?.revoked == true,
                                        homeTLS: saved?.homeTLS == true, debug: Self.debugBuild, tap: tap,
                                        newKey: saved?.newKey == true)
    }

    /// A row's session dial with `trust`: over the row's wired interface first when it says "Wired"
    /// (`wiredDial`), else as listed. `tried`: rows of the same saved Mac whose pin already failed
    /// (§7.6). True when it dialed. Main thread.
    @discardableResult
    func dialRow(_ mac: FoundMac, macID: String?, trust: DiscoveryPolicy.HomeTrust, tagNamed: Bool, tried: [String] = [],
                 tap: Bool = false) -> Bool {
        guard let endpoint = mac.endpoint else { return false }
        let pairing = tap ? nil : reconnect?.dialPairing
        let row = HomeRow(id: mac.id, tagNamed: tagNamed, tried: tried, tapped: tap)
        if let wired = wiredDial(for: mac) {
            #if DEBUG
            print("dialing \(mac.name) on \(wired.via)")
            #endif
            return connect(to: wired.endpoint, name: mac.name, macID: macID, fallback: endpoint, trust: trust, row: row, dialPairing: pairing)
        }
        return connect(to: endpoint, name: mac.name, peerToPeer: mac.direct, macID: macID, trust: trust, row: row, dialPairing: pairing)
    }

    /// Where a row whose Mac the network browser saw on a wired interface (`FoundMac.wired`, the
    /// row says "Wired") is dialled first: its Bonjour service resolved on that interface alone, so
    /// the connection runs over the cable (with Wi-Fi up too, an unconstrained dial took either,
    /// 2026-09-25), and how the DEBUG console names it. Nil for any other row, dialled as listed.
    /// Main thread.
    func wiredDial(for mac: FoundMac) -> (endpoint: NWEndpoint, via: String)? {
        guard mac.route == .network else { return nil }
        #if DEBUG
        if let test = Self.wiredTest { return (test, "\(test) (wired test)") }
        if let test = pathTest, mac.name == test.name {
            return mac.method == .wired ? (test.cable, "\(PathTest.cableName) (wired; path test: \(test.cable))") : nil
        }
        #endif
        guard let wired = mac.wired, case .service(let name, let type, let domain, _)? = mac.endpoint else { return nil }
        return (.service(name: name, type: type, domain: domain, interface: wired), "\(wired.name) (wired)")
    }

    /// Where a session that lost the cable dials its Mac (`followBestPath`'s move down): the row's
    /// Bonjour service resolved on the Wi-Fi interface the browser saw it on (`FoundMac.wifi`), the
    /// form a Wired row's cable is dialled in, so nothing races the cable that just went, with the
    /// row as listed, unconstrained, as the fallback (`moveUnconstrained`); the row as listed when it
    /// names no Wi-Fi interface. And how the DEBUG console names it. Nil for a Direct or Remote row,
    /// which a session never moves to. Main thread.
    private func wifiDial(for mac: FoundMac) -> (endpoint: NWEndpoint, via: String, fallback: NWEndpoint?)? {
        guard mac.route == .network, let endpoint = mac.endpoint else { return nil }
        #if DEBUG
        if let test = pathTest, mac.name == test.name { return (test.wifi, "\(PathTest.wifiName) (path test: \(test.wifi))", nil) }
        #endif
        if let wifi = mac.wifi, case .service(let name, let type, let domain, _) = endpoint {
            return (.service(name: name, type: type, domain: domain, interface: wifi), "\(wifi.name) (Wi\u{2011}Fi)", endpoint)
        }
        return (endpoint, "the row as listed", nil)
    }

    /// Connects to a Bonjour result's endpoint through the home door, or straight to an address
    /// (DEBUG `-SillConnect`). `name` is what the status line calls the Mac until its window list
    /// brings its own name. `peerToPeer` only for a Mac seen over peer-to-peer Wi-Fi alone. `macID`:
    /// the saved Mac the row is, when its tag said so. With a `fallback` this is a wired dial
    /// (`wiredDial`): not ready within DiscoveryPolicy.wiredWait, or unable to go on, it gives way
    /// to `fallback`, the row as listed, dialled unconstrained (`dialUnconstrained`). `trust`: how
    /// the session speaks to the door (docs/home-pairing-plan.md §7.2): plain, connected at `.ready`
    /// as before; or TLS, pinned as the trust says, and connected at its first window list
    /// (`homeSessionReady`), since with TLS 1.3 the connection is ready before the Mac has judged
    /// this device's key. `row`: the row it was dialed from. False when a TLS dial finds no key and
    /// none can be made (the status says so).
    @discardableResult
    func connect(to endpoint: NWEndpoint, name: String, peerToPeer: Bool = false, macID: String? = nil, fallback: NWEndpoint? = nil,
                 trust: DiscoveryPolicy.HomeTrust = .plain, row: HomeRow? = nil,
                 dialPairing expectedPairing: SavedMacPairing? = nil) -> Bool {
        let dialPairing: SavedMacPairing?
        if case .saved(let pin) = trust {
            guard let macID, let mac = savedMac(macID), let current = SavedMacPairing(mac),
                  current.pin == pin, expectedPairing == nil || expectedPairing == current else { return false }
            dialPairing = current
        } else {
            guard expectedPairing == nil else { return false }
            dialPairing = nil
        }
        // A TLS dial's parameters need this device's key, made now at its first one. A pin refused
        // (-9808) ends the dial as its `.waiting` would have: a Bonjour row's connection never says
        // so itself, it prepares again and again (DeviceTLS.options), and the tap's "Connecting to…"
        // stayed for good (Noah, 2026-09-27).
        let refused = WeakConnection()
        guard let params = sessionParameters(trust, peerToPeer: peerToPeer, onPinRefused: { [weak self] in
            guard let self, let c = refused.connection else { return }
            refused.connection = nil   // once per connection
            #if DEBUG
            print("home: this device's pin refused the key that answered as \(name) (-9808)")
            #endif
            DispatchQueue.main.async {
                guard self.connection === c, !self.connected else { return }
                if let fallback {
                    self.dialUnconstrained(after: c, fallback, name: name, macID: macID, trust: trust, row: row, why: "met another key (-9808)")
                    return
                }
                self.connectionLost(c, error: .tls(DiscoveryPolicy.pinRefused))
                c.cancel()
            }
        }) else { return false }
        // One connection at a time. A tap on the connect screen racing the reconnect timer used to
        // open two: both then read from whichever `connection` pointed at, interleaving headers
        // and payloads, while the other was never read and the host evicted it after 4 s.
        if let old = connection {
            connection = nil
            old.cancel()      // its .cancelled callback is ignored: connectionLost checks identity
        }
        if let dialPairing, !dialPairing.matches(savedMac(dialPairing.macID)) { return false }
        cancelRemoteDial()
        abandonMove()         // a new session: an old one's move to the network is moot
        resetPath()           // …and so is what the old one knew of its path
        sessionListed = false // …and its host is not yet known
        sessionHost = nil
        refusedListing = nil
        resetHomeMove()       // …and what a remote session knew of its move home
        resetPointerFeed()    // …and the Mac has the pointer until this device's first input (Q6)
        microphoneSessionStarted()          // …and its microphone's offers (a move's hand-over keeps the recording)
        hostName = name
        var bonjourName: String?
        if case .service(let service, _, _, _) = endpoint { bonjourName = service }
        session = Session(route: peerToPeer ? .direct : .network, macID: macID, bonjourName: bonjourName, home: trust, row: row,
                          endpoint: endpoint, dialPairing: dialPairing)
        goodbye = nil
        status = peerToPeer ? "Connecting to \(name) directly…" : "Connecting to \(name)…"
        #if DEBUG
        if trust.tls { print("home: dialing \(name) over TLS, \(DiscoveryPolicy.pin(trust) == .anyKey ? "any key" : "pinned")") }
        #endif
        let c = NWConnection(to: endpoint, using: params)
        beginSoundSession(on: c, away: false)
        // The hello first, written to `c` before it becomes the session's connection below: from
        // then on the session can send through the link before `.ready` (a coast's end as the
        // stream screen goes, the pointer's viewport 200 ms after a tear-down), and a send made
        // before `.ready` goes out once it is ready, in the order made. Sent at `.ready`, the hello
        // came after such a message, and a Mac with a device floor refuses a device whose first
        // message is not its hello. Over TLS the send waits for the handshake.
        let paired = Self.isPaired(trust)
        if dialPairing == nil { sendHello(on: c, paired: paired) }
        var wasReady = false   // the handler runs on `queue`, one state at a time
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // Ready again after waiting: the session reads `c` already (a second read loop would
                // split its messages), and its path is back.
                guard !wasReady else { self.sessionReadyAgain(c); return }
                wasReady = true
                let direct = peerToPeer && Self.runsPeerToPeer(c.currentPath)
                let path = c.currentPath
                let seen = trust.tls ? RemoteTLS.peerFingerprint(c) : nil
                DispatchQueue.main.async {
                    guard self.connection === c else { c.cancel(); return }   // replaced while connecting
                    if let dialPairing {
                        guard seen == dialPairing.pin,
                              self.link.sendDeferredHello(Self.helloMessage(paired: paired), on: c) else {
                            c.cancel()
                            return
                        }
                    }
                    self.connectedDirectly = direct
                    self.session?.route = direct ? .direct : .network
                    // An open door's session keeps the key its first connection saw: every later one pins it,
                    // and so does a reconnect after a tap under its name that sees none (`openKeys`).
                    if let t = self.session?.home { self.session?.home = DiscoveryPolicy.trust(t, readyWith: seen) }
                    if let name = self.session?.bonjourName, let key = DiscoveryPolicy.reconnectKey(lost: self.session?.home) {
                        self.openKeys[name] = key
                    }
                    self.setRoute(from: path, fresh: true)
                    self.pathSignals = PathSignals()
                    self.lastPongAt = ProcessInfo.processInfo.systemUptime
                    if trust.tls {
                        self.awaitFirstList(c)   // connected at its first window list (`homeSessionReady`)
                    } else {
                        self.markConnected(endpoint: endpoint, name: name)
                    }
                    if dialPairing != nil {
                        self.queue.async {
                            self.startMeasuring(c, remote: false)
                            self.startReading(c, paired: paired)
                        }
                    }
                }
                if dialPairing == nil {
                    self.startMeasuring(c, remote: false)
                    self.startReading(c, paired: paired)
                }
            case .waiting(let e):
                print("connection waiting: \(e)")
                // Once `c` carries the session (a wired dial's too), waiting again means its path is gone.
                self.sessionWaiting(c)
                if let fallback {   // a wired dial that cannot go on (the cable just pulled, say)
                    DispatchQueue.main.async {
                        self.dialUnconstrained(after: c, fallback, name: name, macID: macID, trust: trust, row: row, why: "is waiting (\(e))")
                    }
                    return
                }
                // A TLS error while connecting (this device's pin refused the Mac's key, -9808): the
                // dial is over at once, and its end says what it means (`homeSessionEnded`).
                if trust.tls, RemoteTLS.status(of: e) != nil {
                    DispatchQueue.main.async {
                        guard self.connection === c, !self.connected else { return }
                        self.connectionLost(c, error: e)
                        c.cancel()
                    }
                    return
                }
                // A tap's dial says so; the automatic reconnect's keeps its own line (DiscoveryPolicy.
                // reconnectLine), which would otherwise flip with every dial.
                DispatchQueue.main.async {
                    if self.connection === c, self.reconnect == nil { self.status = "Waiting for \(name)…" }
                }
                // A connection that never gets past waiting would block every reconnect path
                // (they all require `connection == nil`): give it five seconds, then let it go. Its
                // end is one dial that did not connect when it is the automatic reconnect's
                // (StreamClient+Remote's `sessionEnded`).
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.connection === c, !self.connected else { return }
                    c.cancel()
                }
            case .failed(let e):
                print("connection failed: \(e)")
                if let fallback {
                    // Queued before the cancel's .cancelled, whose connectionLost then finds `c`
                    // replaced by the unconstrained dial.
                    DispatchQueue.main.async {
                        self.dialUnconstrained(after: c, fallback, name: name, macID: macID, trust: trust, row: row, why: "failed (\(e))")
                    }
                } else {
                    self.connectionLost(c, error: e)
                }
                c.cancel()   // Network.framework releases a failed connection only once cancelled
            case .cancelled:
                // Either disconnect() cancelled it (state already cleaned up) or the host closed it.
                self.connectionLost(c)
            default:
                break
            }
        }
        refused.connection = c
        followRoute(of: c)
        if dialPairing != nil { link.deferHello(on: c) }
        connection = c        // before start: .ready can be delivered before the next line runs
        c.start(queue: queue)
        if reconnect == nil {
            // Not the automatic reconnect's dial (a tap's, the session after a pairing, `-SillConnect`):
            // its first window list within DiscoveryPolicy.tapDialDeadline, or it ends with words, so
            // "Connecting to…" never stays (a wired dial's fallback counts afresh from its own dial).
            DispatchQueue.main.asyncAfter(deadline: .now() + DiscoveryPolicy.tapDialDeadline) { [weak self] in
                guard let self, self.connection === c, !self.connected, self.reconnect == nil else { return }
                if self.reconnectingWindow { self.retryWindowSelection(); return }
                #if DEBUG
                print("session: \(name) not connected in \(DiscoveryPolicy.tapDialDeadline) s (\(c.state)); giving up")
                #endif
                self.connection = nil
                c.cancel()                                   // its .cancelled finds it replaced
                self.tearDown(status: DiscoveryPolicy.HomeCopy.noAnswer(mac: name))
                self.updateDiscovery()
            }
        }
        if let fallback {
            DispatchQueue.main.asyncAfter(deadline: .now() + DiscoveryPolicy.wiredWait) { [weak self] in
                self?.dialUnconstrained(after: c, fallback, name: name, macID: macID, trust: trust, row: row,
                                        why: "did not connect in \(DiscoveryPolicy.wiredWait) s")
            }
        } else if reconnect != nil {
            // The automatic reconnect's dial (a tap clears `reconnect` first) must get ready. Every
            // look of the reconnect needs `connection == nil` (its remote dial too), so a dial that
            // never does would hold it for good, and one can: a row dialed as its registration goes
            // (Sill quit or died without a goodbye, the row's last second) leaves the Bonjour resolve
            // waiting with no end, in `.preparing`, where only `.waiting` has a limit (above), and so
            // does one to a Mac a Bonjour Sleep Proxy answers for (its record stays while the Mac
            // sleeps, issue #69), or a Mac stopped mid-handshake. Let go after reconnectDialWait,
            // the reconnect keeps what it was (its loss, its remote dials' timing, its count of
            // dials of the row), and looks again: the Mac's row listed by then (back under another
            // name, say) when DiscoveryPolicy.redialRow says, else its remote dial when due. Until
            // 2026-10 nothing looked again (tearDown never does), and a row that stayed listed was
            // dialled twice in all. A wired dial gets this through its fallback, which has none.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.reconnectDialWait) { [weak self] in
                guard let self, self.connection === c, !self.connected, self.reconnect != nil, c.state != .ready else { return }
                #if DEBUG
                print("reconnect: \(name) not ready in \(Self.reconnectDialWait) s (\(c.state)); letting it go and looking again")
                #endif
                self.connection = nil
                c.cancel()                                                 // its .cancelled finds it replaced
                self.tearDown(status: self.status, restartSearch: false)
                self.reconnectIfListed()
            }
        }
        return true
    }

    /// The session is connected: at `.ready` for a plain door, at its first window list over TLS
    /// (`homeSessionReady`). The automatic reconnect's session (its `reconnect` is kept until now; a
    /// tap clears it) goes on with the last session's tour decision. The reconnect ends, the nearby
    /// search stops, and a session over AWDL or on Wi-Fi with the cable listed may move at once. Main
    /// thread.
    func markConnected(endpoint: NWEndpoint?, name: String) {
        sessionConnected(reconnected: reconnect != nil)
        reconnect = nil
        // Connected: no ask is left waiting (a pairing through a link's addresses leaves one), so the
        // home card never comes back for it with the connect screen.
        cancelHomeAsk(idleStatus: false)
        connected = true
        askedNearby = false
        connectedAt = Date()
        pinRefusedRows = []
        status = "Connected to \(name)"
        updateDiscovery()   // stops the nearby browser; the network one keeps running
        #if DEBUG
        if let endpoint, let test = UserDefaults.standard.string(forKey: "SillMoveTest") {
            beginMoveTest(endpoint: endpoint, name: name, mode: test)
        }
        if let test = UserDefaults.standard.string(forKey: "SillPathTest") {
            beginPathTest(name: name, spec: test)
        }
        #endif
        moveToNetworkIfListed()   // over AWDL: the network may list this Mac already
        followBestPath()
    }

    /// A wired dial, `c`, that has not connected: cancelled, and `fallback`, the row as listed,
    /// dialled unconstrained, as it was before the wired preference, once (it has no fallback of
    /// its own), under the status line the dial showed ("Reconnecting…" stays). Only while `c` is
    /// still the connection and not ready: a tap may have replaced it meanwhile, or it connected at
    /// the last moment. Main thread.
    private func dialUnconstrained(after c: NWConnection, _ fallback: NWEndpoint, name: String, macID: String?,
                                   trust: DiscoveryPolicy.HomeTrust, row: HomeRow?, why: String) {
        guard connection === c, !connected, c.state != .ready else { return }
        #if DEBUG
        print("wired dial \(why); dialing unconstrained")
        #endif
        let shown = status
        // Cancels `c`, whose .cancelled finds it replaced; the same trust, so never plain for a TLS door.
        connect(to: fallback, name: name, macID: macID, trust: trust, row: row, dialPairing: session?.dialPairing)
        status = shown
    }

    /// A move's connection (from AWDL, to the cable, to Wi-Fi, a reconnect over the cable): as the
    /// session's own connections are dialed (`sessionParameters`), never peer-to-peer (a move goes
    /// to the network), pinned to the key the session trusts. The move home's (`fromRemote`) has a
    /// trust of its own, the saved Mac's key pinned (`homeMoveTrust`: a remote session has no home
    /// trust, and its door is the remote one), and a pin refused ends it at once
    /// (`homeMovePinRefused` through `refused`, the connection these parameters are for), where a
    /// Bonjour row's connection would prepare again and again until the move's 5 s. Should this
    /// device's key be unreadable (it cannot be: the session's first connection was made with it,
    /// and it stays in memory), parameters that never connect, so the move fails as any failed move
    /// does and nothing goes out plain to a TLS door.
    private func moveParameters(_ kind: MoveKind, refused: WeakConnection) -> NWParameters {
        if kind == .fromRemote {
            if let trust = homeMoveTrust, let params = sessionParameters(trust, peerToPeer: false, onPinRefused: { [weak self] in
                guard let self, let c = refused.connection else { return }
                refused.connection = nil   // once per connection
                DispatchQueue.main.async { self.homeMovePinRefused(c) }
            }) { return params }
            return DeviceTLS.refusing(peerToPeer: false, queue: queue)
        }
        let trust = session?.home ?? .plain
        if let params = sessionParameters(trust, peerToPeer: false) { return params }
        return DeviceTLS.refusing(peerToPeer: false, queue: queue)
    }

    private static let helloPayload = (unpaired: makeHelloPayload(paired: false), paired: makeHelloPayload(paired: true))

    /// This device's hello (kind 23): its version, build, protocol and name. DEBUG: `-SillHelloVersion <v>`
    /// replaces the version, for a host's device floor under test.
    private static func makeHelloPayload(paired: Bool) -> Data {
        var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        #if DEBUG
        if let v = UserDefaults.standard.string(forKey: "SillHelloVersion"), !v.isEmpty { version = v }
        #endif
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        // The codecs of the Mac's sound it plays: a Mac sends kind 43 only to a device that lists one.
        let playsAudio = AudioOutput.supportsScopedAudio
        var hello = Hello(appVersion: version, build: build, protocol: SillProtocol.current, device: ClientStatsReporter.deviceName,
                          audio: playsAudio ? AudioCodec.devicePlays : nil, offConsoleView: LockedMac.viewGeneration)
        if playsAudio { hello.scopedAudio = AudioFormat.scopedGeneration }
        hello.scopedScroll = 1
        if paired {
            hello.scopedSiblingFollow = 1
            hello.scopedWindowSwitch = ScopedWindowSwitch.generation
            hello.sessionCheck = SessionCheck.version
            hello.viewerModes = ViewerModeState.version
            hello.mirrorAutomaticControl = 1
            hello.scopedFieldFocus = ScopedFieldFocus.generation
            hello.scopedFieldTap = ScopedFieldTap.generation
            hello.scopedSlider = ScopedSlider.generation
            hello.unlockDialog = UnlockDialog.generation
            hello.mirrorFieldFocus = 1
            hello.mirrorFieldTap = ScopedFieldTap.mirrorGeneration
            hello.mirrorWorkspaces = ViewerMirrorState.Workspaces.version
            hello.compactQuality = 1
            hello.viewerCredit = 1
            hello.pipPictureOwner = 1
            hello.terminalInputFeedback = 1
            hello.macTerminal = MacTerminal.generation
            hello.macTerminalResume = MacTerminal.resumeGeneration
            hello.macTerminalPersistence = MacTerminal.persistenceGeneration
            hello.fileSend = UploadWire.generation
            hello.uploadGrantBinding = UploadWire.grantBindingGeneration
            hello.fileReceive = FileTransfer.generation
            hello.virtualDesktop = 1
            hello.approval = 1
            hello.inlineBackspace = InlineFieldEdit.backspaceGeneration
            hello.inlineLiteralInput = InlineFieldGrant.literalInputGeneration
            hello.inlineSubmit = InlineFieldEdit.submitGeneration
            hello.scopedDivider = ScopedDivider.generation
            if MacSignIn.pageURL != nil {
                hello.screenSignIn = ScreenSignIn.generation
                hello.screenSignInAccount = ScreenSignIn.accountGeneration
                hello.screenSignInDisplay = ScreenSignIn.displayGeneration
                hello.screenSignInHandoff = ScreenSignIn.handoffGeneration
            }
        }
        return Wire.encode(hello)
    }

    private static func isPaired(_ trust: DiscoveryPolicy.HomeTrust?) -> Bool {
        if case .saved = trust { return true }
        return false
    }

    /// The hello, the first thing on every session connection, written straight to `c` before
    /// anything else can go out on it: a Mac with a device floor judges the device by its first
    /// message. A tap's, a reconnect's, a wired dial's and its fallback's as the connection is
    /// made, before it becomes the session's (`connect(to:)`: a send made before `.ready` waits
    /// for it, in order, and over TLS for the handshake, so it is the first message inside TLS); a
    /// move's as it is made (`startMove`: from AWDL, to the cable, to Wi-Fi, a rescue's reconnect,
    /// and each one's fallback; nothing else goes out on it before the hand-over); a remote dial's
    /// winner before it becomes the session's (`adopt`). Never on a pairing connection, whose one
    /// message is kind 19. Older Macs skip it. Any thread.
    private static func helloMessage(paired: Bool) -> Data {
        let payload = paired ? helloPayload.paired : helloPayload.unpaired
        return StreamMessage(kind: .hello, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: payload).serialized()
    }

    private func sendHello(on c: NWConnection, paired: Bool) {
        c.send(content: Self.helloMessage(paired: paired), completion: .contentProcessed { _ in })
        #if DEBUG
        let payload = paired ? Self.helloPayload.paired : Self.helloPayload.unpaired
        if let hello = Wire.decode(Hello.self, from: payload) {
            print("hello: sent AppShare \(hello.appVersion ?? "?") (\(hello.build ?? "?")), protocol \(hello.protocol ?? 0)")
        }
        #endif
    }

    // MARK: Moving a session over AWDL to the network

    /// This session runs over peer-to-peer Wi-Fi and the network lists the same Mac by its Bonjour
    /// name: once it has for `moveAfter` without a break, move the session there
    /// (DiscoveryPolicy.moveToNetwork). The device is then on the Mac's network, where AWDL only
    /// costs; a reconnect can land on AWDL at home when the network browser stays silent for a
    /// while (2026-09-24, twice). Not before this connection's first window list, which names the
    /// host the move must reach again (`moveProbed`). Main thread.
    private func moveToNetworkIfListed() {
        guard !hostScopedWindow else { return }
        moveCheck?.cancel()
        moveCheck = nil
        guard connected, connectedDirectly, sessionListed, moving == nil, linkMove == nil, connection != nil,
              let mac = macs.first(where: { $0.name == pathBonjourName && $0.route == .network }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let decision = DiscoveryPolicy.moveToNetwork(listedSince: sightings.since[mac.name], lastAttempt: lastMoveAttempt,
                                                     refusedListing: refusedListing, now: now)
        if decision.move {
            move(to: mac)
        } else if let at = decision.recheckAt {
            let work = DispatchWorkItem { [weak self] in self?.moveToNetworkIfListed() }
            moveCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, at - now), execute: work)
        }
    }

    /// Opens a network connection to `mac` beside the direct one, and hands the session over once
    /// its first window list shows it reaches the same host (`moveProbed`, `finishMove`): make
    /// before break. The Mac keeps a connected device throughout, so it never stops the stream,
    /// which it does at zero devices (a staged window would go home), and the new connection is
    /// sent the running stream: no connect screen, no Desktop restart. A network connection that
    /// fails, has not shown its host within 5 s, or reaches another Mac changes nothing: the
    /// session stays direct and the next try waits `moveRetry` (after another Mac, a new listing
    /// too). A row that says "Wired" is dialled over its wired interface first (`wiredDial`), as a
    /// tap on it is; the wired connection, not ready within DiscoveryPolicy.wiredWait (2.5 s), or
    /// failing or waiting (at once), does not end the move but gives way to the row as listed,
    /// dialled unconstrained with 5 s of its own (`moveUnconstrained`), so a move whose wired dial
    /// did not connect can take up to 7.5 s in all. It is a move up, so `followBestPath` counts its
    /// hysteresis from it. Main thread.
    private func move(to mac: FoundMac) {
        guard let endpoint = mac.endpoint else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastMoveAttempt = now
        lastMoveUp = now
        status = "Switching to Wi\u{2011}Fi…"
        if let wired = wiredDial(for: mac) {
            #if DEBUG
            print("discovery: moving the session to the network on \(wired.via)")
            #endif
            startMove(to: wired.endpoint, kind: .fromDirect, fallback: endpoint)
        } else {
            #if DEBUG
            print("discovery: moving the session to the network")
            #endif
            startMove(to: endpoint, kind: .fromDirect, fallback: nil)
        }
    }

    // MARK: Moving a remote session home

    /// A move home is under way (`fromRemote`). Main thread.
    var moveHomeUnderWay: Bool { moving?.kind == .fromRemote }

    /// This session runs through the remote door (a saved Mac dialed away from home) and the network
    /// lists that same Mac, by its Mac ID (a TXT tag this device resolves), never by name: once it has
    /// for DiscoveryPolicy.moveAfter without a break, move the session home to the network door
    /// (DiscoveryPolicy.moveHome), by the make-before-break move from AWDL, over the door's TLS pinned
    /// to the saved Mac's key (DiscoveryPolicy.moveHomeTrust: never plain; a plain door, a Mac that
    /// removed this device or one to pair with again keeps the session remote). The row is chosen one
    /// by one among those with the Mac's tag (DiscoveryPolicy.moveHomeRow, `homeMoveRows`): a plain
    /// door is passed over, a row found not to be the Mac is not dialed again while listed, and the
    /// fewest tries go first, so a look-alike replaying the tag cannot keep the session from the Mac's
    /// own row (the merge's review, 2026-10-08). The Mac then runs the home quality in one restart,
    /// at this device's full rate (docs/remote-bundle-plan.md §7). Never
    /// for a session made with Connect Remotely (it tests the VPN path from home), never to a Direct
    /// row (not home), never beside another move, and not before the session's first window list and
    /// its own verified kind 18. Main thread.
    func moveHomeIfListed() {
        guard !hostScopedWindow else { return }
        homeMoveCheck?.cancel()
        homeMoveCheck = nil
        // A row no longer listed is forgotten, its refusal and its tries: listed again, it is tried afresh.
        homeMoveRows = homeMoveRows.keeping(listed: Set(macs.filter { $0.route == .network }.map(\.id)))
        guard connected, let s = session, s.route.isRemote, s.embeddedPeerID == nil, s.why != .connectRemotely, sessionListed, moving == nil, linkMove == nil, !sessionDead,
              connection != nil, homeInfo.latest != nil, let id = s.macID, let saved = savedMac(id) else { return }
        // Every network row whose tag names the session's saved Mac, by row: one not refused, at a door
        // that speaks TLS, dialed pinned to the saved Mac's key, never plain, never an ask (a plain door
        // is passed over; a Mac that removed this device or has a new key keeps the session remote).
        let rows = macs.filter { $0.route == .network && $0.macID == id }
        guard let pick = DiscoveryPolicy.moveHomeRow(rows: rows.map { (id: $0.id, door: $0.door) }, known: homeMoveRows,
                                                     revoked: saved.revoked == true, newKey: saved.newKey == true,
                                                     savedPin: saved.fingerprintData),
              let mac = rows.first(where: { $0.id == pick.id }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let listing = savedSightings.since[id]
        let failures = failedHomeMoves.map { $0.listing == listing ? $0.count : 0 } ?? 0
        let decision = DiscoveryPolicy.moveHome(listedSince: listing, lastAttempt: lastHomeMove, failures: failures, now: now)
        if decision.move {
            moveHome(to: mac, listing: listing, trust: pick.trust)
        } else if let at = decision.recheckAt {
            #if DEBUG
            if failures == 0, homeMoveAnnounced != listing {
                homeMoveAnnounced = listing
                print("remote: \(mac.name) (\(id)) is on this network: moving the session home in \(String(format: "%.1f", at - now)) s")
            }
            #endif
            let work = DispatchWorkItem { [weak self] in self?.moveHomeIfListed() }
            homeMoveCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, at - now), execute: work)
        }
    }

    /// Opens a network connection to the saved Mac's row beside the remote one (the cable first when
    /// the row says Wired, as a tap dials it), with `trust`, TLS pinned to the saved Mac's key, its
    /// hello first inside TLS (`startMove`), sends it the home viewport, reads it to its window list
    /// and kind 18 (`probeMove`, `moveProbed`), and hands the session over with a fence
    /// (`finishMove`). It counts as a move up for `followBestPath`. Main thread.
    private func moveHome(to mac: FoundMac, listing: Double?, trust: DiscoveryPolicy.HomeTrust) {
        guard let endpoint = mac.endpoint else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastHomeMove = now
        lastMoveUp = now
        homeMoveRows.tries[mac.id, default: 0] += 1
        homeMoveListing = listing
        homeMoveName = mac.name
        homeMoveTrust = trust
        homeMoveRow = HomeRow(id: mac.id, tagNamed: true)
        homeInfo.moveStarted()
        homeMoveViewport = lastViewport.map { v -> Viewport in
            var home = v
            home.fps = StreamClient.wantedFPS(remote: false)
            return home
        }
        if let wired = wiredDial(for: mac) {
            #if DEBUG
            print("remote: moving the session home on \(wired.via)")
            #endif
            startMove(to: wired.endpoint, kind: .fromRemote, fallback: endpoint)
        } else {
            #if DEBUG
            print("remote: moving the session home (the row as listed)")
            #endif
            startMove(to: endpoint, kind: .fromRemote, fallback: nil)
        }
    }

    /// The move home's kind 18 speaks for the saved Mac this session is with: its signature checks, the
    /// key that signed it is the saved pin, its Mac ID is the session's, and it is at least as new as
    /// the newest one this remote session had received when the move started (DiscoveryPolicy.
    /// HomeMoveInfo's floor; the Mac signs one afresh for every catalog). Main thread.
    private func homeInfoChecks(_ signed: SignedMacInfo?) -> Bool {
        guard let verified = signed?.verified(), let id = session?.macID, let saved = savedMac(id),
              saved.fingerprintData == verified.fingerprint, verified.info.macID == id else { return false }
        return homeInfo.accepts(verified.info.issuedAt)
    }

    /// The move home's pinned dial met another key (-9808, DeviceTLS's `onPinRefused`): not the
    /// saved Mac, whose key this session holds through the remote door right now, so nothing is
    /// paired again (DiscoveryPolicy.afterPinRefused is a session dial's, and a new key there would
    /// end this working session's Mac): a look-alike replaying the Mac's tag, or another Mac. Its row
    /// is refused as another launch's is (`refuseHomeMove`: not dialed again while listed), and the
    /// session stays remote unless another row with the Mac's tag is the Mac. Main thread.
    private func homeMovePinRefused(_ c: NWConnection) {
        guard let move = moving, move.connection === c, move.kind == .fromRemote else { return }
        refuseHomeMove(c, why: "\(homeMoveName ?? hostName) on the network answered with another key (-9808)")
    }

    /// Forgets what a remote session knew of its move home (a new session, or none). Main thread.
    private func resetHomeMove() {
        homeMoveCheck?.cancel()
        homeMoveCheck = nil
        lastHomeMove = nil
        failedHomeMoves = nil
        homeMoveRows = DiscoveryPolicy.HomeRows()
        homeMoveListing = nil
        homeMoveName = nil
        homeMoveViewport = nil
        homeMoveTrust = nil
        homeMoveRow = nil
        homeInfo = DiscoveryPolicy.HomeMoveInfo()
        #if DEBUG
        testHomeRows = []
        homeMoveAnnounced = nil
        #endif
    }

    #if DEBUG
    /// `-SillMoveHomeTest to:HOST:PORT|refused|other:PORT` with `-SillDialSaved 1` (docs/remote-bundle-
    /// plan.md S4): a second after the remote session's first window list, the saved Mac is listed as
    /// a network row with the session's Mac ID at a door that requires pairing, so the move home runs
    /// for real against a synthetic host (`SillHost --synthetic --remote --pairing`, its remote door
    /// counting loopback as a VPN, SILL_TEST_REMOTE_ORIGIN=vpn, and its home door at home, speaking
    /// TLS: the move dials it pinned to the saved Mac's key). `to:` lists that address (the host's home
    /// door, 127.0.0.1:PORT); `refused` lists port 1 of the remote session's own host, where nothing
    /// listens (each try fails; the back-off); `other:PORT` that host's PORT, another synthetic host:
    /// another launch (the same identity) or another key, refused once and not again while listed.
    /// Main thread.
    private func beginMoveHomeTest(_ mode: String) {
        guard session?.route.isRemote == true, let id = session?.macID, testHomeRows.isEmpty,
              let host = session?.candidate?.host else { return }
        let listed: NWEndpoint
        if mode == "refused" {
            listed = .hostPort(host: NWEndpoint.Host(host), port: 1)
        } else if mode.hasPrefix("other:"), let number = UInt16(mode.dropFirst(6)), let port = NWEndpoint.Port(rawValue: number) {
            listed = .hostPort(host: NWEndpoint.Host(host), port: port)
        } else if mode.hasPrefix("to:"), let address = Self.address(String(mode.dropFirst(3))) {
            listed = address
        } else {
            print("remote: move home test: \(mode)? (to:HOST:PORT, refused or other:PORT)")
            return
        }
        // A name of its own: on this Mac the simulator's browser also lists Sill.app under the Mac's
        // name, and a row of the same name would hide this one.
        let name = hostName + " (home test)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.connected, self.session?.route.isRemote == true else { return }
            self.testHomeRows = [(name, listed, id)]
            print("remote: move home test: \(name) (\(id)) listed on the network at \(listed)")
            self.discoveryChanged()
        }
    }
    #endif

    /// The move's connection, to `endpoint`, with its own 5 s. With a `fallback` its first dial is
    /// pinned to an interface (the cable, for a move from AWDL to a Wired row; Wi-Fi, for a move off
    /// the cable), and gives way to `fallback` dialled unconstrained when not ready within
    /// DiscoveryPolicy.wiredWait, or unable to go on (`moveUnconstrained`). A move to the cable has
    /// none (the row as listed could be Wi-Fi again, and never Wi-Fi to Wi-Fi): its wired dial not
    /// ready within wiredWait, or unable to go on, ends the move (`giveUpMove`). Main thread.
    private static func serviceLabel(_ endpoint: NWEndpoint) -> String? {
        if case .service(let name, _, _, _) = endpoint { return name }
        return nil
    }

    private func resolveLinkMove(to endpoint: NWEndpoint, fallback: NWEndpoint?, target: ConnectionLink.Target,
                                 pairing: SavedMacPairing, owner: NWConnection, kind: MoveKind) {
        guard linkMove == nil else { return }
        let row = macs.first { $0.savedID == target.macID && $0.name == Self.serviceLabel(endpoint) }
        let interfaces = [row?.linkInterface, row?.wired, row?.wifi].compactMap { $0 }
        var seenRoutes = Set<String>()
        let routes = [endpoint, fallback].compactMap { $0 }.flatMap {
            RemoteConnector.BonjourRoute.advertised($0, interfaces: interfaces, direct: false)
        }.filter { seenRoutes.insert($0.key).inserted }
        let move = LinkMove(owner: owner, pairing: pairing, kind: kind)
        linkMove = move
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let jobs: [(Double) -> [LinkDestination]] = routes.map { route in
                { deadline in RemoteConnector.resolve(route, deadline: deadline).map { (route, $0) } }
            }
            let destinations = RemoteDialPolicy.resolveLinkRoutes(jobs: jobs)
            var seen = Set<String>()
            let checked = destinations.filter { seen.insert($0.candidate.key + "|" + $0.route.interface.name).inserted }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.linkMove?.token == move.token, self.connection === move.owner else { return }
                self.linkMove?.attempts = .init(checked, deadline: move.deadline)
                self.startNextLinkMove(move.token)
            }
        }
    }

    private func startNextLinkMove(_ token: UUID) {
        guard let move = linkMove, move.token == token, connection === move.owner,
              goodbye == nil, let target = session?.connectionLink else { return }
        if finishIfOwnerRemoved(move.owner) { return }
        guard session?.dialPairing == move.pairing, move.pairing.matches(savedMac(move.pairing.macID)),
              target.matches(savedMac(target.macID)) else {
            finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
            return
        }
        while let attempt = linkMove?.attempts?.next(now: .now()) {
            let destination = attempt.destination
            guard let number = UInt16(exactly: destination.candidate.port), number > 0,
                  let port = NWEndpoint.Port(rawValue: number) else { continue }
            let host = NWEndpoint.Host(destination.candidate.host)
            if case .name = host { continue }
            startMove(to: .hostPort(host: host, port: port), kind: move.kind, fallback: nil,
                      checkedRoute: destination.route, checkedDeadline: attempt.deadline)
            return
        }
        linkMove = nil
        settleFailedMove(owner: move.owner, kind: move.kind)
    }

    private func startMove(to endpoint: NWEndpoint, kind: MoveKind, fallback: NWEndpoint?,
                           checkedRoute: RemoteConnector.BonjourRoute? = nil, checkedDeadline: DispatchTime? = nil) {
        guard let owner = connection, !finishIfOwnerRemoved(owner) else { return }
        let pairing = session?.dialPairing
        if let pairing, !pairing.matches(savedMac(pairing.macID)) {
            finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
            return
        }
        let target = session?.connectionLink
        if let target, checkedRoute == nil {
            guard goodbye == nil else { return }
            guard let pairing else { finishDisconnect(status: ConnectionLink.Failure.needsPairing.message); return }
            resolveLinkMove(to: endpoint, fallback: fallback, target: target, pairing: pairing, owner: owner, kind: kind)
            return
        }
        let refused = WeakConnection()
        let params: NWParameters
        if let target {
            guard let checkedRoute, target.matches(savedMac(target.macID)),
                  let pinned = sessionParameters(.saved(pin: target.pin), peerToPeer: checkedRoute.direct,
                                                  onPinRefused: { refused.connection?.cancel() }) else {
                linkMove = nil
                settleFailedMove(owner: owner, kind: kind)
                return
            }
            params = pinned
            params.prohibitedInterfaceTypes = [.cellular, .other]
            params.requiredInterface = checkedRoute.interface
        } else {
            params = moveParameters(kind, refused: refused)
        }
        let authorize = pairing.map(pairingAuthorization)
        let checked: CheckedMoveAttempt?
        if let checkedDeadline {
            guard authorize != nil, let linkMove, linkMove.owner === owner else { return }
            checked = CheckedMoveAttempt(token: linkMove.token, receipt: .init(deadline: checkedDeadline),
                                         authorize: { [link] action in link.withCurrentAuthority(on: owner, action) })
        } else {
            checked = nil
        }
        let c = NWConnection(to: endpoint, using: params)
        refused.connection = c
        // Its own hello first, written to `c` as it is made, as `connect(to:)` does: every move's
        // connection (from AWDL, to the cable, to Wi-Fi, a rescue's, each fallback's) is a new
        // session connection to the Mac, and a Mac with a device floor judges it by its first
        // message (inside TLS at a TLS home door). Nothing else goes out on it before the
        // hand-over: what the session sends meanwhile waits in SessionLink (a fence, a hold), which
        // releases it onto `c` only after.
        if authorize == nil { sendHello(on: c, paired: Self.isPaired(kind == .fromRemote ? homeMoveTrust : session?.home)) }
        moving = Move(connection: c, owner: owner, kind: kind, checked: checked)
        // A move up gives up; a reconnect over the cable (`sessionDead`) has the row as listed for
        // its fallback instead, whose own dial has the move's 5 s.
        let givesUp = checkedDeadline == nil && kind == .toCable && !sessionDead
        // The move home's first message after the hello, at `.ready` and before the probe: the home
        // viewport, straight to `c` (not through SessionLink: a viewport reorders no input, and the
        // Mac keeps a rate per connection). It is the new connection's first viewport, which the Mac
        // waits for to take the home quality and this device's full rate in one restart. Built here,
        // on the main thread (UIScreen, `lastViewport`).
        let homeViewport: Data? = kind == .fromRemote ? homeMoveViewport.map { viewport in
            var probeViewport = viewport
            probeViewport.fitSharedWindow = nil
            return StreamMessage(kind: .viewport, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                 payload: Wire.encode(probeViewport)).serialized()
        } : nil
        var wasReady = false   // the handler runs on `queue`, one state at a time
        // One handler for both lives of `c`: until it takes over, `moveEnded` acts (it checks
        // `moving`); after, `connectionLost` and `sessionWaiting` do (they check `connection`).
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard !wasReady else { self.sessionReadyAgain(c); return }   // as in `connect`
                wasReady = true
                if let pairing {
                    DispatchQueue.main.async {
                        let viewport = !self.appInBackground && self.sceneInFront ? homeViewport : nil
                        guard self.moving?.connection === c, self.moving?.owner === owner,
                              self.connection === owner, c.state == .ready,
                              target == nil || self.goodbye == nil,
                              checkedDeadline.map({ DispatchTime.now() < $0 }) ?? true,
                              target == nil || RemoteConnector.matchesCheckedPath(c, endpoint: endpoint),
                              RemoteTLS.peerFingerprint(c) == pairing.pin,
                              self.link.withCurrentAuthority(on: owner, {
                                  self.sendHello(on: c, paired: true)
                                  if let viewport { c.send(content: viewport, completion: .contentProcessed { _ in }) }
                              }) else {
                            checked?.receipt.stopReceiving()
                            c.cancel()
                            return
                        }
                        self.queue.async { self.probeMove(c, untilMacInfo: kind == .fromRemote, checked: checked) }
                    }
                } else if let homeViewport {
                    DispatchQueue.main.async {
                        guard self.moving?.connection === c, self.connection === owner, c.state == .ready else { return }
                        if !self.appInBackground, self.sceneInFront {
                            c.send(content: homeViewport, completion: .contentProcessed { _ in })
                        }
                        self.queue.async { self.probeMove(c, untilMacInfo: kind == .fromRemote) }
                    }
                } else {
                    self.probeMove(c, untilMacInfo: kind == .fromRemote)
                }
            case .waiting(let e):
                self.sessionWaiting(c)
                if checkedDeadline != nil {
                    DispatchQueue.main.async {
                        guard self.moving?.connection === c else { return }
                        self.moveEnded(c)
                    }
                } else if let fallback {
                    DispatchQueue.main.async { self.moveUnconstrained(after: c, fallback, why: "is waiting (\(e))") }
                } else if givesUp {
                    DispatchQueue.main.async { self.giveUpMove(c, why: "is waiting (\(e))") }
                }
            case .failed(let e):
                print(kind == .fromDirect ? "move to the network failed: \(e)"
                      : kind == .fromRemote ? "remote: the move home's connection failed: \(e)" : "path: the move's connection failed: \(e)")
                if let fallback {   // queued first: the moveEnded below then finds the move gone on
                    DispatchQueue.main.async { self.moveUnconstrained(after: c, fallback, why: "failed (\(e))") }
                }
                checked?.receipt.stopReceiving()
                c.cancel()
                self.connectionLost(c, error: e)
                DispatchQueue.main.async { self.moveEnded(c) }
            case .cancelled:
                checked?.receipt.stopReceiving()
                self.connectionLost(c)
                DispatchQueue.main.async { self.moveEnded(c) }
            default:
                break
            }
        }
        followRoute(of: c)   // from the hand-over on
        guard link.withCurrentAuthority(on: owner, { c.start(queue: queue) }) else {
            c.cancel()
            if !finishIfOwnerRemoved(owner) { finishDisconnect(status: ConnectionLink.Failure.needsPairing.message) }
            return
        }
        if let fallback {
            DispatchQueue.main.asyncAfter(deadline: .now() + DiscoveryPolicy.wiredWait) { [weak self] in
                self?.moveUnconstrained(after: c, fallback, why: "did not connect in \(DiscoveryPolicy.wiredWait) s")
            }
        } else if givesUp {
            DispatchQueue.main.asyncAfter(deadline: .now() + DiscoveryPolicy.wiredWait) { [weak self] in
                self?.giveUpMove(c, why: "did not connect in \(DiscoveryPolicy.wiredWait) s")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: checkedDeadline ?? (.now() + 5)) { [weak self] in
            guard let self, self.moving?.connection === c else { return }
            // Not taken over in 5 s: the session stays where it is. The move ends before `c` is
            // cancelled: a `.ready` can still be delivered after the cancel, and a list read meanwhile
            // must find the move over (`moveProbed` checks `moving`) rather than hand the session to
            // a dead connection.
            self.moveEnded(c)
            c.cancel()
        }
    }

    /// The move's pinned dial, `c`, has not connected: the move goes on over the network row as
    /// listed, dialled unconstrained, once, with 5 s of its own, and `c` is cancelled. Only while
    /// `c` is still the move's and not ready. Main thread.
    private func moveUnconstrained(after c: NWConnection, _ fallback: NWEndpoint, why: String) {
        guard let move = moving, move.connection === c, c.state != .ready else { return }
        #if DEBUG
        switch move.kind {
        case .fromRemote: print("remote: the move home's dial on the cable \(why); dialing the row as listed")
        case .fromDirect: print("discovery: the wired move \(why); moving unconstrained")
        case .toCable: print("path: the dial on the cable \(why); dialing the row as listed")
        case .toWifi: print("path: the dial on Wi\u{2011}Fi \(why); dialing the row as listed")
        }
        #endif
        startMove(to: fallback, kind: move.kind, fallback: nil)   // `moving` from here: `c`'s moveEnded does nothing
        c.cancel()
    }

    /// A move to the cable whose wired dial, `c`, has not connected: the move ends, the session stays
    /// on Wi-Fi, and `c` is cancelled. Only while `c` is still the move's and not ready. Main thread.
    private func giveUpMove(_ c: NWConnection, why: String) {
        guard moving?.connection === c, c.state != .ready else { return }
        #if DEBUG
        print("path: the dial on the cable \(why)")
        #endif
        moveEnded(c)   // before the cancel, as at the move's 5 s
        c.cancel()
    }

    /// On `queue`, once the network connection is ready: reads it up to its first window list,
    /// keeping every message for the session's read loop to replay should it take over, and hands
    /// the list's host to `moveProbed`. Ticks, frames or a broadcast can come before the list: the
    /// Mac adds a connection to its broadcasts before its catalog goes out. A goodbye (kind 22)
    /// before the list goes to `moveSaidGoodbye`, and the reading goes on to the Mac's close. A read
    /// that fails, a message cut short, or one bigger than the session's reader takes
    /// (MessageReader's caps), cancels `c`, which ends the move (`moveEnded`). Its own reads, whole
    /// messages at a time: its 5 s bound it, and it reads only up to the first window list. The move
    /// home (`untilMacInfo`) hands that list to `homeListProbed`, which reads on (`listed`: its launch
    /// ID) to the kind 18 that follows it when it comes from this session's launch (the catalog's
    /// order is 2, 16, 18: a millisecond more), and `moveProbed` checks that against the saved Mac.
    private func probeMove(_ c: NWConnection, kept: [ReceivedHostPacket] = [], untilMacInfo: Bool = false,
                           listed: String?? = nil, checked: CheckedMoveAttempt? = nil) {
        let stop = {
            checked?.receipt.stopReceiving()
            c.cancel()
        }
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { [weak self] data, _, isComplete, error in
            let headerReceivedAt = data?.first == StreamMessageKind.windowList.rawValue
                ? ProcessInfo.processInfo.systemUptime : 0
            guard let self else { return }
            guard let data, let header = StreamMessage.parseHeader(data) else {
                if isComplete || error != nil { stop() }
                return
            }
            // The session reader's caps (docs/remote-access-plan.md §3.7): nothing a Sill host sends
            // is bigger, and waiting for what such a header announces would hold whatever follows
            // until the move's 5 s run out.
            let cap = StreamMessage.maxHostPayload(for: header.kind)
            guard header.payloadLength <= cap else {
                print("move to the network: closing, the host announced a \(header.payloadLength)-byte message (kind \(header.kind.rawValue))")
                stop()
                return
            }
            let next = { (packet: ReceivedHostPacket) in
                let payload = packet.payload
                if header.kind == .fileTransfer {
                    self.probeMove(c, kept: kept, untilMacInfo: untilMacInfo, listed: listed, checked: checked)
                    return
                }
                let kept = kept + [packet]
                if header.kind == .goodbye {
                    if let checked {
                        // Record the authenticated refusal before dispatching to main. The timeout
                        // may already be queued, but it must settle whatever this socket recorded.
                        if checked.receipt.record(payload, authorize: checked.authorize) {
                            DispatchQueue.main.async { self.moveEnded(c) }
                        } else {
                            stop()
                        }
                        return
                    }
                    // Queued on main before the `.cancelled` that the Mac's close brings (read on
                    // below), so `moveEnded` finds what it said. One that does not decode is a
                    // reason this build does not know, as in `handle`.
                    let goodbye = Wire.decode(Goodbye.self, from: payload) ?? Goodbye(reason: "")
                    DispatchQueue.main.async { self.moveSaidGoodbye(c, goodbye) }
                }
                if untilMacInfo, let host = listed {
                    // The move home: after the window list, read on to kind 18.
                    guard header.kind == .macInfo else { self.probeMove(c, kept: kept, untilMacInfo: true, listed: listed, checked: checked); return }
                    let signed = Wire.decode(SignedMacInfo.self, from: payload)
                    DispatchQueue.main.async { self.moveProbed(c, kept: kept, host: host, macInfo: signed) }
                    return
                }
                guard header.kind == .windowList else { self.probeMove(c, kept: kept, untilMacInfo: untilMacInfo, listed: listed, checked: checked); return }
                guard let list = Wire.decode(WindowList.self, from: payload) else { stop(); return }
                if untilMacInfo { DispatchQueue.main.async { self.homeListProbed(c, kept: kept, host: list.launchID) }; return }
                DispatchQueue.main.async { self.moveProbed(c, kept: kept, host: list.launchID) }
            }
            if header.payloadLength == 0 { next(ReceivedHostPacket(header, Data(), clock: { headerReceivedAt })); return }
            c.receive(minimumIncompleteLength: header.payloadLength, maximumLength: header.payloadLength) { data, _, isComplete, error in
                // As in MessageReader: fewer bytes than announced is the connection ending
                // mid-message, never a message to keep.
                guard let data, data.count == header.payloadLength else {
                    if isComplete || error != nil || data != nil { stop() }
                    return
                }
                next(ReceivedHostPacket(header, data, clock: { headerReceivedAt }))
            }
        }
    }

    /// The move home's first window list is in: another launch of Sill, or another Mac, is refused at
    /// once (a host without an identity sends no kind 18 to wait for); the same launch is read on
    /// to its kind 18 (`probeMove`, then `moveProbed`). Main thread.
    private func homeListProbed(_ c: NWConnection, kept: [ReceivedHostPacket], host: String?) {
        guard let move = moving, move.connection === c else {
            if connection !== c { c.cancel() }
            return
        }
        guard connection === move.owner, c.state == .ready,
              move.checkedDeadline.map({ DispatchTime.now() < $0 }) ?? true else { c.cancel(); return }
        guard DiscoveryPolicy.sameHost(sessionHost, host) else {
            refuseHomeMove(c, why: "\(hostName) on the network is another launch of AppShare, or another Mac")
            return
        }
        probeMove(c, kept: kept, untilMacInfo: true, listed: .some(host), checked: move.checked)
    }

    /// A row the move home found not to be this session's Mac: not dialed again while it is listed
    /// (DiscoveryPolicy.HomeRows); another row with the Mac's tag is tried at once. Main thread.
    private func refuseHomeMove(_ c: NWConnection, why: String) {
        print("remote: move home refused: \(why)")
        if let row = homeMoveRow { homeMoveRows.refused.insert(row.id) }
        c.cancel()   // moveEnded, from .cancelled
    }

    /// The move's connection's first window list is in: the session goes over if the list comes
    /// from the host this session runs on (DiscoveryPolicy.sameHost). Main thread.
    private func moveProbed(_ c: NWConnection, kept: [ReceivedHostPacket], host: String?,
                            macInfo: SignedMacInfo? = nil) {
        guard let move = moving, move.connection === c else {
            if connection !== c { c.cancel() }
            return
        }
        // Failed since its list came: its handler's `moveEnded` follows, so `moving` is left for it.
        guard c.state == .ready, move.checkedDeadline.map({ DispatchTime.now() < $0 }) ?? true else {
            c.cancel()
            return
        }
        guard connection === move.owner else { c.cancel(); return }
        if move.checkedDeadline != nil, goodbye != nil { c.cancel(); return }
        if let pairing = session?.dialPairing, !pairing.matches(savedMac(pairing.macID)) {
            finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
            return
        }
        if move.kind == .fromRemote {
            // The same launch of Sill, and a kind 18 the saved Mac signed at least as recently as this
            // session's own when the move began. The handshake, pinned to the saved Mac's key, has
            // proved the Mac already (pairing at home: the home door speaks TLS, and nothing of this
            // device reaches another key); this says it a second time, for a millisecond: a TXT tag
            // and a kind 18 captured before this session are not enough either way.
            let why: String?
            if !DiscoveryPolicy.sameHost(sessionHost, host) {
                why = "\(hostName) on the network is another launch of AppShare, or another Mac"
            } else if !homeInfoChecks(macInfo) {
                why = "the home door's kind 18 is not this Mac's, or older than this session's"
            } else {
                why = nil
            }
            if let why {
                refuseHomeMove(c, why: why)
                return
            }
            finishMove(c, kind: move.kind, kept: kept)
            return
        }
        guard DiscoveryPolicy.sameHost(sessionHost, host) else {
            if move.kind == .fromDirect {
                // Another Mac of this name, on the network while this one is reached over AWDL: the
                // two share no link, so mDNS renamed neither. Not tried again while that listing lasts.
                print("move to the network refused: \(hostName) on the network is another Mac")
                refusedListing = sightings.since[pathBonjourName]
            } else {
                // Sill relaunched on the Mac, most likely: the session's own connection is to the
                // launch that went, and the reconnect joins the new one when that connection ends.
                // Or another Mac of this name on the cable: a move up does not try that listing of
                // the cable again (DiscoveryPolicy's `refusedCable`).
                print("path: move refused: \(hostName) there is another Mac, or another launch of AppShare")
                if move.kind == .toCable, !sessionDead { refusedCable = upListing }
            }
            c.cancel()   // moveEnded, from .cancelled
            return
        }
        finishMove(c, kind: move.kind, kept: kept)
    }

    /// The Mac said goodbye on the move's connection before its first window list: it closes that
    /// connection unserved (a device floor above this build refused it, "update", or Sill is
    /// quitting), and its close ends the move (`moveEnded`) right after this. A session whose own
    /// connection has gone (`sessionDead`: a rescue's reconnect, or a move to Wi-Fi that carries
    /// it) then ends as a refusal on any connection ends (StreamClient+Remote's `sessionEnded`): with
    /// the Mac's words, and without dialling that Mac again unless the goodbye asks for it. A
    /// session still running stays where it is, and a move up does not try the listing that
    /// refused it again while that lasts, as with another Mac (`moveProbed`). Main thread.
    private func moveSaidGoodbye(_ c: NWConnection, _ goodbye: Goodbye) {
        guard let move = moving, move.connection === c else { return }
        if sessionDead {
            self.goodbye = goodbye
        } else {
            noteMoveRefusal(move.kind, goodbye: goodbye)
        }
    }

    private func noteMoveRefusal(_ kind: MoveKind, goodbye: Goodbye) {
        let reason = goodbye.reason.isEmpty ? "unreadable" : goodbye.reason
        switch kind {
        case .fromRemote:
            print("remote: move home refused: \(homeMoveName ?? hostName) on the network said goodbye (\(reason))")
            if let row = homeMoveRow { homeMoveRows.refused.insert(row.id) }
        case .fromDirect:
            print("move to the network refused: \(hostName) on the network said goodbye (\(reason))")
            refusedListing = sightings.since[pathBonjourName]
        case .toCable:
            print("path: move refused: \(hostName) on the cable said goodbye (\(reason))")
            refusedCable = upListing
        case .toWifi:
            print("path: move refused: \(hostName) on Wi\u{2011}Fi said goodbye (\(reason))")
        }
    }

    private func currentLinkMove(_ move: Move, candidate: CheckedMoveAttempt) -> LinkMove? {
        guard let checked = linkMove, checked.token == candidate.token, connection === move.owner,
              checked.owner === move.owner, session?.dialPairing == checked.pairing else { return nil }
        return checked
    }

    private func revokeLinkMovePairing(_ checked: LinkMove) {
        if let next = SavedMacs.revoking(checked.pairing, in: savedMacs) {
            savedMacs = next
            persistSavedMacs()
        }
    }

    /// Settlement after the candidate receipt has been sealed. Main thread.
    private func settleLinkMoveRefusal(_ move: Move, candidate: CheckedMoveAttempt, goodbye candidateGoodbye: Goodbye,
                                       ownerEnding: Bool = false) {
        guard let checked = currentLinkMove(move, candidate: candidate) else { return }
        if finishIfOwnerRemoved(move.owner) { return }
        linkMove = nil
        guard checked.pairing.matches(savedMac(checked.pairing.macID)) else {
            finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
            return
        }
        let goodbye = GoodbyePolicy.handoverRefusal(owner: self.goodbye, candidate: candidateGoodbye)
        if goodbye.reason == Goodbye.removed {
            revokeLinkMovePairing(checked)
            finishDisconnect(status: DiscoveryPolicy.HomeCopy.removed(mac: hostName, device: Self.deviceWord))
            return
        }
        noteMoveRefusal(move.kind, goodbye: goodbye)
        settleFailedMove(owner: move.owner, kind: move.kind, refusal: goodbye, ownerEnding: ownerEnding)
    }

    /// The move's connection reaches this session's host: it takes the session over and the old one
    /// closes. The session reads it at once (first what `probeMove` kept). What this device sends
    /// waits until the Mac has read everything sent on the old connection (SessionLink's fence): a
    /// release sent now must not overtake its press still on the slow link. So for a move up (from
    /// AWDL, or to the cable) even when iOS has said the old connection's path is gone, which can
    /// pass: a fence that never comes back is let go after `fenceTimeout`. Not for a move to Wi-Fi,
    /// whose old path is gone, nor when the old connection is (a reconnect): what waited since the
    /// move began (SessionLink's hold) goes out on the new connection at once, and the old one is
    /// dropped with whatever it still held, which must not reach the Mac late should its path come
    /// back. What any new connection starts afresh starts afresh here too, the screen aside: the
    /// Mac's settings come again on this connection (the ledger's rule 7), the Desktop rule starts
    /// over, and the panel gives the first state its two seconds. Main thread.
    private func finishMove(_ c: NWConnection, kind: MoveKind, kept: [ReceivedHostPacket]) {
        if let owner = connection, finishIfOwnerRemoved(owner) { return }
        if let move = moving, let candidate = move.checked, let goodbye = candidate.receipt.seal() {
            moving = nil
            c.cancel()
            settleLinkMoveRefusal(move, candidate: candidate, goodbye: goodbye)
            return
        }
        linkMove = nil
        moving = nil
        // The session this move was for must still run: over AWDL for a move from AWDL (a direct
        // session that ended meanwhile reconnects by itself, to the network row), not over it for
        // `followBestPath`'s, and through the remote door for the move home.
        guard connected, let old = connection, connectedDirectly == (kind == .fromDirect),
              !hostScopedWindow, kind != .fromRemote || session?.route.isRemote == true else { c.cancel(); return }
        clearMacSignIn()
        appleUpdateOffered = false
        if appleUpdateRequest != nil { endAppleUpdate("The update connection changed.") }
        fileReceiver.interrupt()
        fileSender.clear()
        hostFileReceiveOffered = false
        fileWireLock.withLock {
            uploadWireOwner = nil
            uploadWireGrant = nil
            uploadWireRevision &+= 1
            fileWireOwner = nil
            fileWireEnded = nil
        }
        // From here `c` is the session's: the old connection's pings and one-second windows stop at
        // their next turn, since each checks that it is still `connection`, and its read loop goes on
        // only until the fence's pong (`deliver`), or stops at once without a fence.
        let reconnected = sessionDead
        let fenced = kind != .toWifi && !reconnected
        endBackgroundGrace()
        if fenced {
            let nonce = withUnsafeBytes(of: UInt64.random(in: .min ... .max)) { Data($0) }
            let fencePing = StreamMessage(kind: .ping, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: nonce)
            guard link.handOver(from: old, to: c, fencePing: fencePing.serialized(), nonce: nonce) else {
                c.cancel()
                finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
                return
            }
        } else {
            let released = link.adopt(c, from: old)
            guard connection === c else {
                c.cancel()
                finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
                return
            }
            old.forceCancel()
            closeSoon(released?.close ?? [])
            if !manualSourceUnconfirmed {
                switch active {
                case .none:
                    let expected = closedWindowDesktop?.resumeWindow(on: ObjectIdentifier(old), choices: choicesSent)
                        ?? confirmedManualWindow.map(Self.manualIdentity)
                    if let expected { resumeSource = (c, .window(expected)) }
                case .desktop: resumeSource = (c, .desktop)
                case .window(let id):
                    let expected = windows.first { $0.id == id }.map(Self.manualIdentity)
                    resumeSource = (c, expected.map(MovedSource.window) ?? .desktop)
                }
            }
            #if DEBUG
            let waiting = (released?.waiting ?? 0) > 0 ? " (\(released!.waiting) wait for an earlier hand-over's fence)" : ""
            print("path: no fence (the old connection\(reconnected ? " is gone" : "'s path is gone")): \(released?.held ?? 0) held messages went out on the new connection\(waiting)")
            #endif
        }
        if let previous = resumeSource, previous.owner === old { resumeSource = (c, previous.source) }
        if let previous = backgroundWindowToResume, previous.owner === old {
            backgroundWindowToResume = (c, previous.previous)
        }
        queuedAutomaticSource = nil
        queuedManualSource = nil
        if confirmedManualInput?.owner === old { retireManualInput() }
        deferredAutomaticDesktopOwner = nil
        closedWindowDesktop = closedWindowDesktop?.moved(from: ObjectIdentifier(old), to: ObjectIdentifier(c),
                                                          choices: choicesSent)
        if let deadline = closedWindowDesktop?.deadline { armClosedWindowDesktopWake(on: c, at: deadline) }
        sound.sessionMoved(to: ObjectIdentifier(c), sendListen: soundSender(for: c))
        // The microphone's offer, with the recording's epoch, goes again on the new connection (behind the fence).
        microphoneMoved()
        // The Mac takes the new connection for a new device and reports the pointer to it at once,
        // having read nothing on it: while this device had the pointer, that report is its own doing
        // and must not bring up the Mac's arrow (docs/pointer-visibility-plan.md §7.3). Its control
        // carries over until its first input there (SessionLink has restarted the count already).
        if pointerFeed.handedOver() {
            #if DEBUG
            print("pointer: carried over to the new connection; this device keeps the pointer")
            #endif
        }
        if kind == .toCable, !reconnected { failedUps = nil }   // a move up that completed: the back-off starts again
        if kind == .fromRemote {
            // Home: the session is a network one from here, its route line gone and its readout's
            // word read from the new connection (below). Its liveness and pings are the home rule's
            // (`startMeasuring(remote: false)`). Its connections from now on, a move to the cable or
            // to Wi-Fi included, are pinned to the saved Mac's key as the move's were (`session.home`,
            // `moveParameters`), and how it ends is a session at home's (StreamClient+Home's
            // `homeSessionEnded`: a goodbye "removed" revokes, the Mac's key pinned); the row it came
            // to is its row. The saved Mac's home door speaks TLS: never dialed plain again.
            session?.candidate = nil
            if let name = homeMoveName { session?.bonjourName = name; hostName = name }
            session?.home = homeMoveTrust
            session?.row = homeMoveRow
            session?.endpoint = c.endpoint
            if let id = session?.macID, let next = SavedMacs.seenOverTLS([id], in: savedMacs) {
                savedMacs = next
                persistSavedMacs()
            }
            remoteRoute = nil
            sound.setAway(false)   // the jitter cover takes home's bounds, and nothing else resets (rules 2 and 7)
            homeInfo = DiscoveryPolicy.HomeMoveInfo()
            failedHomeMoves = nil
            homeMoveTrust = nil
            homeMoveRow = nil
        }
        connectedDirectly = false
        session?.route = .network
        sessionDead = false
        pathSignals = PathSignals()
        lastPongAt = ProcessInfo.processInfo.systemUptime
        setRoute(from: c.currentPath, fresh: true)   // the new connection's, which carries the session now
        status = "Connected to \(hostName)"
        soundAcrossMove = macHasSound
        settings.reset()
        settingsProblem = nil
        settingsExpiry?.cancel()
        settingsExpiry = nil
        lastRttMaxMs = nil
        connectedAt = Date()
        scopedWindowSwitch = nil
        scopedFieldFocusOffered = false
        scopedFieldFocus = nil
        pendingScopedSwitch = nil
        scopedPictureScope = nil
        presentedMirrorInputPicture = nil
        mirrorFieldFocus = nil
        mirrorLatestTap = nil
        endScopedSlider(tapScope: nil, live: false)
        windowPicker = nil
        pickerDeniedUntil = nil
        pickerLastRequest.removeAll()
        windowSelection = nil
        desktopRecheck?.cancel()           // the new connection's first list decides afresh
        desktopRecheck = nil
        #if DEBUG
        switch kind {
        case .fromRemote: print(reconnected ? "remote: the session carried on over the move home (its remote connection went)" : "remote: the session moved home")
        case .fromDirect: print("discovery: the session moved to the network")
        case .toCable: print(reconnected ? "path: the session carried on over a new connection (the cable's dial)" : "path: the session moved to the cable")
        case .toWifi: print("path: the session moved to Wi\u{2011}Fi")
        }
        #endif
        let paired = Self.isPaired(session?.home)
        queue.async {
            self.startMeasuring(c, remote: false)
            for m in kept {
                self.deliver(m, from: c, paired: paired, replaying: true)
            }
            if self.connection === c, self.creditConnection === c {
                self.sendViewerCredit(on: c, now: CACurrentMediaTime(), force: true)
            }
            self.startReading(c, paired: paired)
        }
        // The Mac keeps a frame rate per connection: this one's viewport is the first thing the new
        // connection carries once the fence is down, and the old one closes half a second after
        // that (`fenceEnded`), so the stream's rate never falls back to the default. After the move
        // home, the home viewport it already sent at `.ready` (the away one's 60 fps would take the
        // new connection's rate down, and StreamScreen's re-send on `remoteRoute` up again: two more
        // restarts); through `sendViewport` it becomes `lastViewport`, and the Mac finds it unchanged.
        if viewportHeld != nil {
            pictureBackInSill()
        } else if let v = kind == .fromRemote ? (homeMoveViewport ?? lastViewport) : lastViewport {
            sendViewport(v)
        }
        if kind == .fromRemote { homeMoveViewport = nil }
        // The Mac sends its menus only to a connection that asked, and answers a request on the
        // connection it came on, which the session no longer reads: the menus waiting settle, and
        // the new connection asks for the top level (the same Mac: its menus stay meanwhile).
        menusMoved()
        // The Mac keeps the clipboard's subscription per connection: the new one subscribes too.
        clipboardMoved()
        if fenced {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fenceTimeout) { [weak self] in
                guard let self, let released = self.link.release(old) else { return }
                self.fenceEnded(old, released, why: kind == .fromDirect ? "no pong on the direct connection"
                                : kind == .fromRemote ? "no pong on the remote connection" : "no pong on the old connection")
            }
        }
        updateDiscovery()
        followBestPath()
    }

    /// A move's fence is down: the Mac has read everything sent on the direct connection (or it
    /// closed, or never answered), and what waited has gone out on the network connection, unless
    /// another fence or a hold still stands (two hand-overs in a row). The old connections close
    /// once what waited has gone out (`Released.close`). Any thread.
    private func fenceEnded(_ old: NWConnection, _ released: SessionLink.Released, why: String) {
        #if DEBUG
        let waiting = released.waiting > 0 ? " (\(released.waiting) still wait for another fence, or a hold)" : ""
        print("discovery: fence down (\(why)) after \(Int((released.seconds * 1000).rounded())) ms; \(released.held) held messages went out over the network\(waiting)")
        #endif
        closeSoon(released.close)
        if released.clear {
            DispatchQueue.main.async { [weak self] in
                self?.retryScopedViewport()
                self?.resumeDeferredSource()
            }
        }
    }

    /// Old connections whose fences are down, now that what waited has gone out on the session's
    /// connection: each closes half a second later, once the viewport, which went first, has
    /// reached the Mac. Any thread.
    private func closeSoon(_ olds: [NWConnection]) {
        guard !olds.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { for c in olds { c.cancel() } }
    }

    /// The move's connection closed before it took the session over, or reached another Mac or
    /// launch: the session stays where it was. From AWDL, the next try waits `moveRetry`; for
    /// `followBestPath`'s, the plan looks again (its hysteresis; after a move up, longer each time:
    /// DiscoveryPolicy.upWait). A move off the cable gives back what it held to the cable's
    /// connection, whose path may yet come back. A reconnect (the old connection gone) that did not
    /// complete ends the session. Main thread.
    private func moveEnded(_ c: NWConnection) {
        guard let move = moving, move.connection === c else { return }
        if finishIfOwnerRemoved(move.owner) { return }
        let refusal = move.checked?.receipt.seal()
        moving = nil
        if move.checked != nil { c.cancel() }
        guard connection === move.owner else { return }
        if let pairing = session?.dialPairing, !pairing.matches(savedMac(pairing.macID)) {
            finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
            return
        }
        if let candidate = move.checked {
            if let refusal {
                settleLinkMoveRefusal(move, candidate: candidate, goodbye: refusal)
            } else {
                startNextLinkMove(candidate.token)
            }
            return
        }
        settleFailedMove(owner: move.owner, kind: move.kind)
    }

    private func settleFailedMove(owner: NWConnection, kind: MoveKind, refusal: Goodbye? = nil,
                                  ownerEnding: Bool = false) {
        guard connection === owner, !finishIfOwnerRemoved(owner) else { return }
        let requiresCable = kind == .toWifi && session?.connectionLink != nil
        let settlement = GoodbyePolicy.MoveFailure(sessionDead: sessionDead || ownerEnding,
            rollbackAvailable: !requiresCable || cableCanReplay(on: owner), refusal: refusal)
        if case .end(let refusal) = settlement {
            if let refusal { goodbye = refusal }
            #if DEBUG
            print(kind == .toCable ? "path: the reconnect over the cable did not complete, and the old connection is gone: the session ends"
                  : kind == .fromRemote ? "remote: the move home did not complete, and the remote connection is gone: the session ends"
                  : "path: the move to Wi\u{2011}Fi did not complete, and the old connection is gone: the session ends")
            #endif
            endSession()
            if refusal != nil { owner.cancel() }
            return
        }
        if connected { status = "Connected to \(hostName)" }
        switch kind {
        case .fromRemote:
            // Still remote. A move that did not complete: the next try waits DiscoveryPolicy.upWait,
            // counted for this listing, and goes to the row tried least (DiscoveryPolicy.moveHomeRow). A
            // refused row is not a failure: another row with the Mac's tag is tried at once.
            if let listing = homeMoveListing, !(homeMoveRow.map { homeMoveRows.refused.contains($0.id) } ?? false) {
                let count = failedHomeMoves.map { $0.listing == listing ? $0.count + 1 : 1 } ?? 1
                failedHomeMoves = (listing, count)
                #if DEBUG
                print("remote: the move home did not complete (\(count) in a row); the next try in \(Int(DiscoveryPolicy.upWait(failures: count))) s")
                #endif
            }
            homeMoveViewport = nil
            homeMoveTrust = nil
            homeMoveRow = nil
            homeInfo.moveEnded()
            if refusal == nil { moveHomeIfListed() }
        case .fromDirect:
            #if DEBUG
            print("discovery: the move did not complete; the session stays direct")
            #endif
            if refusal == nil { moveToNetworkIfListed() }
        case .toCable:
            if let listing = upListing {
                failedUps = (listing, failedUps.map { $0.listing == listing ? $0.count + 1 : 1 } ?? 1)
            }
            #if DEBUG
            print("path: the move to the cable did not complete (\(failedUps?.count ?? 0) in a row); the session stays on Wi\u{2011}Fi")
            #endif
            if refusal == nil { followBestPath() }
        case .toWifi:
            let released = connection.flatMap { link.unhold($0) }
            closeSoon(released?.close ?? [])
            if finishIfOwnerRemoved(owner) { return }
            retryScopedViewport()
            resumeDeferredSource()
            #if DEBUG
            print("path: the move to Wi\u{2011}Fi did not complete; the session stays on the cable (\(released?.held ?? 0) held messages went out on it)")
            #endif
            if refusal == nil { followBestPath() }
        }
    }

    /// Stops a move under way and its timer (a new session, or none), and drops a hand-over still
    /// waiting for its fence, or a hold: what it held belonged to the session that ended. Main thread.
    private func abandonMove() {
        linkMove = nil
        moveCheck?.cancel()
        moveCheck = nil
        if let move = moving {
            _ = move.checked?.receipt.seal()
            moving = nil
            move.connection.cancel()
        }
        for c in link.dropHandOver() { c.cancel() }
    }

    // MARK: Following the best path

    /// Runs DiscoveryPolicy.pathPlan on the session as it stands and acts on it (Noah, 2026-09-25):
    /// a session over Wi-Fi moves to the cable once the network browser has listed its Mac on it for
    /// `cableSettle`, one over the cable moves to Wi-Fi at once when the cable's path is gone, each by
    /// the make-before-break move a session over AWDL takes to the network, and at most once per
    /// `pathHysteresis` each way (up, longer after moves that did not complete, and never again to a
    /// listing of the cable that reached another Mac). A move may start while an earlier hand-over's
    /// fence is still up: SessionLink keeps what waits until every fence is down. Called when the
    /// browsers' results change, when iOS says something of the session connection's path, at the
    /// session's first window list, after a move, and at the plan's own look again. Main thread.
    private func cableCanReplay(on owner: NWConnection) -> Bool {
        connection === owner && owner.state == .ready
            && !DiscoveryPolicy.pathGone(pathInput(now: ProcessInfo.processInfo.systemUptime))
    }

    private func followBestPath() {
        guard !hostScopedWindow else { return }
        if let owner = connection, finishIfOwnerRemoved(owner) { return }
        if let pairing = session?.dialPairing, !pairing.matches(savedMac(pairing.macID)) {
            finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
            return
        }
        if let pending = linkMove {
            guard pending.kind == .toWifi, !sessionDead, cableCanReplay(on: pending.owner) else { return }
            let move = moving
            let refusal = move?.checked?.receipt.seal()
            moving = nil
            move?.connection.cancel()
            if let move, let candidate = move.checked, let refusal {
                settleLinkMoveRefusal(move, candidate: candidate, goodbye: refusal)
                return
            }
            linkMove = nil
            closeSoon(link.unhold(pending.owner)?.close ?? [])
            if finishIfOwnerRemoved(pending.owner) { return }
            resumeDeferredSource()
            status = "Connected to \(hostName)"
            return
        }
        pathCheck?.cancel()
        pathCheck = nil
        guard connected, connection != nil, sessionListed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let input = pathInput(now: now)
        if let move = moving {
            // A move off the cable whose path has come back meanwhile: the cable works, so the
            // session stays on it, and what waited goes out on it.
            guard move.kind == .toWifi, !sessionDead, !DiscoveryPolicy.pathGone(input),
                  session?.connectionLink == nil || cableCanReplay(on: move.owner) else { return }
            moving = nil
            move.connection.cancel()
            let released = connection.flatMap { link.unhold($0) }
            closeSoon(released?.close ?? [])
            if finishIfOwnerRemoved(move.owner) { return }
            resumeDeferredSource()
            #if DEBUG
            print("path: the cable's path came back: the move to Wi\u{2011}Fi is called off (\(released?.held ?? 0) held messages went out on the cable)")
            #endif
            return
        }
        switch DiscoveryPolicy.pathPlan(input) {
        case .stay(let why, let at):
            #if DEBUG
            if why != lastKept {
                lastKept = why
                print("path: kept: \(why.text)\(at.map { String(format: " (looking again in %.1f s)", $0 - now) } ?? "")")
            }
            #endif
            if let at {
                let work = DispatchWorkItem { [weak self] in self?.followBestPath() }
                pathCheck = work
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, at - now), execute: work)
            }
        case .moveTo(.wired, let interface):
            guard let mac = macs.first(where: { $0.name == pathBonjourName && $0.route == .network }),
                  let wired = wiredDial(for: mac) else { return }
            #if DEBUG
            lastKept = nil
            print(input.upFailures > 0 ? "path: the cable is still listed: moving the session to \(interface) again (\(input.upFailures) did not complete)"
                  : "path: the cable appeared: moving the session to \(interface)")
            print("path: dialing \(hostName) on \(wired.via)")
            #endif
            lastMoveUp = now
            upListing = input.wiredSince
            startMove(to: wired.endpoint, kind: .toCable, fallback: nil)
        case .moveTo(.wifi, let interface):
            _ = moveToWifi(interface, now: now, why: "the cable went away: moving to Wi\u{2011}Fi on \(interface)")
        case .reconnectNow(let method, let interface):
            if !reconnectNow(method, interface, now: now) { endSession() }
        case .moveTo(.direct, _):
            break   // never planned: nothing moves a session to Direct
        }
    }

    /// The discovery tables are keyed by service name, which may differ from the saved display label.
    private var pathBonjourName: String { session?.bonjourName ?? hostName }

    /// The session as DiscoveryPolicy.pathPlan reads it. Main thread.
    private func pathInput(now: Double) -> DiscoveryPolicy.PathInput {
        let name = pathBonjourName
        let listing = paths.wiredSince[name]
        return DiscoveryPolicy.PathInput(now: now, route: connectedDirectly ? .direct : route, dead: sessionDead,
                                         pathReported: pathSignals.reported, pathHinted: pathSignals.hinted, lastPong: lastPongAt,
                                         wired: paths.wired[name], wiredSince: listing,
                                         wifi: DiscoveryPolicy.freshWifi(paths, name: name, now: now),
                                         lastUp: lastMoveUp, lastDown: lastMoveDown, refusedCable: refusedCable,
                                         upFailures: failedUps.map { $0.listing == listing ? $0.count : 0 } ?? 0,
                                         remote: session?.route.isRemote ?? false)
    }

    /// Moves the session off the cable to Wi-Fi: the Mac's network row, or the last one that listed
    /// it on Wi-Fi while the browser lists none for a moment (DiscoveryPolicy.wifiFresh), dialled on
    /// its Wi-Fi interface (`wifiDial`). From now on what this device sends waits (`holdSends`) and
    /// goes out on the new connection first. False when there is no row to dial. Main thread.
    private func moveToWifi(_ interface: String, now: Double, why: String) -> Bool {
        let name = pathBonjourName
        let listed = macs.first { $0.name == name && $0.route == .network && paths.wifi[name] != nil }
        guard let mac = listed ?? lastWifiRow[name], let old = connection, let dial = wifiDial(for: mac) else { return false }
        #if DEBUG
        lastKept = nil
        print("path: \(why)")
        print("path: dialing \(hostName) on \(dial.via)")
        #endif
        lastMoveDown = now
        holdSends(old)
        startMove(to: dial.endpoint, kind: .toWifi, fallback: dial.fallback)
        return true
    }

    /// Carries a session whose connection has gone on over a new one at once (DiscoveryPolicy's
    /// `reconnectNow`): over the cable again when the browser still lists it and iOS said nothing
    /// of the path (the Mac closed the connection: it evicts a device that stopped reading, one
    /// suspended in the background for 4 s or more, say), dialled as a tap on its Wired row dials
    /// it, the cable first and the row as listed after DiscoveryPolicy.wiredWait or at once when the
    /// cable's dial cannot go on; else to Wi-Fi (`moveToWifi`). A move to Wi-Fi would bring the
    /// session back to the cable 2 s later. False when there is no row to dial. Main thread.
    private func reconnectNow(_ method: DiscoveryPolicy.Method, _ interface: String, now: Double) -> Bool {
        switch method {
        case .wifi:
            return moveToWifi(interface, now: now, why: "the cable went away with the connection: reconnecting over Wi\u{2011}Fi on \(interface) now")
        case .wired:
            guard let mac = macs.first(where: { $0.name == pathBonjourName && $0.route == .network }), let wired = wiredDial(for: mac),
                  let fallback = mac.endpoint, let old = connection else { return false }
            #if DEBUG
            lastKept = nil
            print("path: the connection went away, the cable did not: reconnecting over it on \(interface) now")
            print("path: dialing \(hostName) on \(wired.via), then the row as listed")
            #endif
            lastMoveUp = now
            holdSends(old)
            startMove(to: wired.endpoint, kind: .toCable, fallback: fallback)
            return true
        case .direct:
            return false   // never planned
        }
    }

    /// From now on what this device sends waits (SessionLink's hold) for the move that carries the
    /// session on, also past a fence still up from an earlier hand-over. `old` is the session's
    /// connection; were it not, nothing it holds would be sent on it anyway. Main thread.
    private func holdSends(_ old: NWConnection) {
        guard !link.hold(old) else { return }
        #if DEBUG
        print("path: nothing held: the connection moved from is no longer the session's")
        #endif
    }

    /// The session connection, `c`, failed or closed. When it ran over the cable (the plan's
    /// `reconnectNow`), the session is not over: it goes on at once, without the connect screen or
    /// the reconnect's retry timer, over the cable again when the browser still lists it and iOS
    /// said nothing of its path, else over Wi-Fi when the Mac is listed there now or was within
    /// DiscoveryPolicy.wifiFresh (a move to Wi-Fi already under way carries it on), and ends only if
    /// that does not complete (`moveEnded`). False when the ordinary end applies: a remote session
    /// (the plan never moves one; its end is the remote reconnect's), and a connection the Mac said
    /// goodbye on (kind 22: it closed it on purpose, "quit" at home, and the session ends with the
    /// words that goodbye deserves rather than after a dial to a Mac that is going). Main thread.
    private func rescue(from c: NWConnection) -> Bool {
        guard connected, sessionListed, goodbye == nil else { return false }
        if linkMove?.owner === c {
            sessionDead = true
            holdSends(c)
            return true
        }
        // The remote connection went while the move home is under way (the hotspot dropped as the
        // home Wi-Fi joined): the move carries the session, without a fence (nothing sent on a dead
        // connection comes back). What the device sends waits from this moment: unlike a move to
        // Wi-Fi, this one held nothing when it started. Settings picks are not held but refused
        // meanwhile (`changeSettings`): made against the away state the panel shows, held they would
        // reach the Mac on the home connection and set the home quality.
        if let move = moving, move.kind == .fromRemote, session?.route.isRemote == true {
            sessionDead = true
            holdSends(c)
            #if DEBUG
            print("remote: the remote connection went while the move home is under way: the move carries the session")
            #endif
            return true
        }
        let now = ProcessInfo.processInfo.systemUptime
        var input = pathInput(now: now)
        input.dead = true
        guard case .reconnectNow(let method, let interface) = DiscoveryPolicy.pathPlan(input) else { return false }
        sessionDead = true
        if let move = moving {
            if move.kind == .toWifi {
                #if DEBUG
                print("path: the old connection is gone too; the move to Wi\u{2011}Fi under way carries the session")
                #endif
                return true
            }
            moving = nil   // a move to the cable cannot be, over the cable; one from AWDL neither
            move.connection.cancel()
        }
        if reconnectNow(method, interface, now: now) { return true }
        sessionDead = false
        return false
    }

    /// The session connection went back to waiting (any thread): when it is the session's, its path
    /// is gone (DiscoveryPolicy's `pathReported`) until it is ready again (`sessionReadyAgain`).
    private func sessionWaiting(_ c: NWConnection) {
        DispatchQueue.main.async {
            guard self.connected, self.connection === c, !self.pathSignals.waiting else { return }
            self.pathSignals.waiting = true
            self.clearMacSignIn()
            #if DEBUG
            print("path: the session's connection is waiting again: its path is gone")
            #endif
            self.followBestPath()
        }
    }

    /// A connection that was ready is ready again, after waiting (any thread): when it is the
    /// session's, its path is back. Nothing else of `.ready` runs again. Main thread from here.
    private func sessionReadyAgain(_ c: NWConnection) {
        sound.connectionReady(ObjectIdentifier(c))
        DispatchQueue.main.async {
            guard self.connected, self.connection === c, self.pathSignals.waiting else { return }
            self.pathSignals.waiting = false
            self.retryScopedViewport()
            #if DEBUG
            print("path: the session's connection is ready again: its path is back")
            #endif
            self.followBestPath()
            self.resumeDeferredSource()
        }
    }

    /// What a path update of the session connection says of its path: gone when it is not satisfied
    /// (`reported` when it names the Mac's address, only `hinted` when it names the service), back
    /// when it is satisfied (a hint whatever it names; a report only when it names the address). An
    /// update that is satisfied and names only the service says nothing more of the connection
    /// (DiscoveryPolicy.describesFlow). Main thread.
    private func readPath(_ path: NWPath) {
        let before = pathSignals
        let address = Self.namesAddress(path)
        if path.status == .satisfied {
            pathSignals.hinted = false
            if address { pathSignals.unsatisfied = false }
        } else if address {
            pathSignals.unsatisfied = true
        } else {
            pathSignals.hinted = true
        }
        guard pathSignals.reported != before.reported || pathSignals.hinted != before.hinted else { return }
        #if DEBUG
        let interfaces = Self.listed(path.availableInterfaces)
        print("path: iOS says the session's path is \(path.status)\(address ? "" : " (for the service, not the Mac's address)"): \(interfaces)")
        #endif
        followBestPath()
    }

    /// The session connection's viability changed. Not viable: it can neither send nor receive now,
    /// its path is gone (`pathReported`). Main thread.
    private func viabilityChanged(_ viable: Bool) {
        guard pathSignals.notViable == viable else { return }
        pathSignals.notViable = !viable
        if !viable { clearMacSignIn() }
        #if DEBUG
        print(viable ? "path: the session's connection is viable again" : "path: the session's connection is not viable: its path is gone")
        #endif
        followBestPath()
    }

    /// A pong came back on the session connection at `at` (systemUptime). Main thread.
    private func heardPong(_ at: Double) {
        #if DEBUG
        if pathTest?.muted == true { return }
        #endif
        lastPongAt = max(lastPongAt, at)
    }

    /// Forgets what the session knew of its path (a new session, or none). Main thread.
    private func resetPath() {
        pathCheck?.cancel()
        pathCheck = nil
        pathSignals = PathSignals()
        sessionDead = false
        lastMoveUp = nil
        lastMoveDown = nil
        upListing = nil
        refusedCable = nil
        failedUps = nil
        resumeSource = nil
        backgroundWindowToResume = nil
        sourceListOwner = nil
        sourceListReceipt = nil
        clearPendingManualSource()
        manualInput = ManualSourceInputBuffer()
        manualSourceUnconfirmed = false
        confirmedManualWindow = nil
        lastUnconfirmedManualSource = nil
        clearAutomaticSources()
        #if DEBUG
        lastKept = nil
        #endif
    }

    #if DEBUG
    /// `-SillMoveTest <mode>` with `-SillConnect host:port`: the address connection counts as a
    /// direct one, and a second later an address is listed as that Mac's network row, so the move
    /// runs for real (policy, timer, second connection, its first window list, the fence, the
    /// hand-over) against synthetic hosts. `1` lists the same address. `refused` lists port 1 of
    /// that host, where nothing listens: every try waits, is given up after 5 s, and the session
    /// stays direct. `other:PORT` lists that port of the same host address: another synthetic host
    /// there is another launch (one try, refused at its first list, none again while it stays
    /// listed); the same host's own port, with `-SillConnect` through a proxy that delays each
    /// direction, is the same launch behind a slow direct link (moved once the fence has waited out
    /// the proxy's round trip). `to:HOST:PORT` lists that address, read as `-SillConnect`'s is
    /// (`address(_:)`, so `to:[::1]:P` lists ::1 rather than the name "[::1]", which never
    /// connected): the same host reached another way, so the route can change at the hand-over
    /// (from 127.0.0.1, no word, to this Mac's fe80::…%en0 address, "Wi-Fi"). Main thread.
    private func beginMoveTest(endpoint: NWEndpoint, name: String, mode: String) {
        guard case .hostPort(let host, _) = endpoint, testNetworkRows.isEmpty else { return }
        let listed: NWEndpoint
        if mode == "1" {
            listed = endpoint
        } else if mode == "refused" {
            listed = .hostPort(host: host, port: 1)
        } else if mode.hasPrefix("other:"), let number = UInt16(mode.dropFirst(6)), let port = NWEndpoint.Port(rawValue: number) {
            listed = .hostPort(host: host, port: port)
        } else if mode.hasPrefix("to:"), let address = Self.address(String(mode.dropFirst(3))) {
            listed = address
        } else {
            return
        }
        connectedDirectly = true
        print("discovery: move test: this session counts as direct")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.connected else { return }
            self.testNetworkRows = [(name, listed)]
            print("discovery: move test: \(name) listed on the network at \(listed)")
            self.discoveryChanged()
        }
    }

    /// `-SillPathTest '<spec>'` with `-SillConnect HOST:PORT`: the session's Mac is listed as a
    /// network row whose interfaces the test changes, so `followBestPath` runs for real against a
    /// synthetic host (the plan, its timers, the second connection, its first window list, the fence
    /// or the hold, the hand-over). The spec, space-separated: `wifi=HOST:PORT` (the row's endpoint,
    /// where a dial to its Wi-Fi goes) and `cable=HOST:PORT` (where a dial to its cable goes), then
    /// events `SECONDS:WHAT`, counted from the session's first `.ready`: `+cable` (the row gains a
    /// wired interface, anpi0, and a session on the cable has its path back), `-cable` (the row loses
    /// it, and a session on the cable is reported unsatisfied, as iOS reports a pulled cable), `cut`
    /// (the row loses it, and a session on the cable has its connection closed at once, with nothing
    /// reported first), `close` (the session's connection closed at once, the row as it is and
    /// nothing reported: the Mac closing it, as it evicts a device that stopped reading), `-row` (the
    /// row loses it, nothing else), `mute` (the session's pongs stop counting, as over a cable gone
    /// silent), `-wifi` and `+wifi` (the row loses or gains en0). On a Mac with the iPad on its
    /// cable, its own `fe80::…%en14` address reads "Wired" and `fe80::…%en0` "Wi-Fi" (the scope),
    /// so the route word changes at each hand-over as it would. A `cable=` that never answers
    /// (192.0.2.1:9), refuses (127.0.0.1:1), accepts and says nothing, or is another synthetic host
    /// (another launch) makes each move to the cable fail its way. `direct` makes the session count
    /// as one over AWDL (as `-SillMoveTest` does), so the row is where the move from AWDL takes it
    /// once listed for 2 s: behind delay proxies, a move to the cable can then land while that
    /// move's fence is still up.
    struct PathTest {
        static let cableName = "anpi0"
        static let wifiName = "en0"
        let name: String
        let wifi: NWEndpoint
        let cable: NWEndpoint
        var cableListed = false
        var wifiListed = true
        var muted = false

        /// The session's Mac as the network browser would list it now: the cable first, as iPadOS
        /// lists it; nil while it is on neither.
        var row: (name: String, endpoint: NWEndpoint, interfaces: [DiscoveryPolicy.Interface])? {
            var interfaces: [DiscoveryPolicy.Interface] = []
            if cableListed { interfaces.append(DiscoveryPolicy.Interface(name: Self.cableName, type: .wiredEthernet)) }
            if wifiListed { interfaces.append(DiscoveryPolicy.Interface(name: Self.wifiName, type: .wifi)) }
            return interfaces.isEmpty ? nil : (name, wifi, interfaces)
        }
    }

    private func beginPathTest(name: String, spec: String) {
        guard pathTest == nil else { return }
        var wifi: NWEndpoint?, cable: NWEndpoint?
        var events: [(at: Double, what: String)] = []
        var direct = false
        for token in spec.split(separator: " ").map(String.init) {
            if token == "direct" {
                direct = true
            } else if token.hasPrefix("wifi=") {
                wifi = Self.address(String(token.dropFirst(5)))
            } else if token.hasPrefix("cable=") {
                cable = Self.address(String(token.dropFirst(6)))
            } else if let colon = token.firstIndex(of: ":"), let at = Double(token[..<colon]) {
                events.append((at, String(token[token.index(after: colon)...])))
            }
        }
        guard let wifi, let cable else {
            print("path test: needs wifi=HOST:PORT and cable=HOST:PORT")
            return
        }
        pathTest = PathTest(name: name, wifi: wifi, cable: cable)
        print("path test: \(name) listed on \(PathTest.wifiName) (dialled at \(wifi)); its cable dialled at \(cable)")
        if direct {
            connectedDirectly = true
            print("path test: this session counts as direct")
        }
        discoveryChanged()
        for event in events {
            DispatchQueue.main.asyncAfter(deadline: .now() + event.at) { [weak self] in self?.pathTestEvent(event.what) }
        }
    }

    private func pathTestEvent(_ what: String) {
        guard var test = pathTest else { return }
        let onCable = connected && route == .wired
        print("path test: \(what)\(onCable ? " (the session is on the cable)" : "")")
        switch what {
        case "+cable":
            test.cableListed = true
            if onCable { pathSignals.unsatisfied = false }
        case "-cable":
            test.cableListed = false
            if onCable {
                pathSignals.unsatisfied = true
                print("path: iOS says the session's path is unsatisfied (path test)")
            }
        case "cut":
            test.cableListed = false
            if onCable, let c = connection { c.forceCancel() }   // its .cancelled reaches connectionLost
        case "close":
            connection?.forceCancel()   // its .cancelled reaches connectionLost
        case "-row":
            test.cableListed = false
        case "mute":
            test.muted = true
        case "-wifi":
            test.wifiListed = false
        case "+wifi":
            test.wifiListed = true
        default:
            print("path test: unknown event \(what)")
            return
        }
        pathTest = test
        discoveryChanged()   // the row as it is now, then followBestPath
    }
    #endif

    /// Whether an established connection runs over peer-to-peer Wi-Fi: its remote address is scoped
    /// to an awdl or llw interface (an IPv6 link-local address carries its interface), or, with no
    /// scope to read, its path offers such an interface. On the network queue.
    private static func runsPeerToPeer(_ path: NWPath?) -> Bool {
        guard let path else { return false }
        if case .hostPort(let host, _)? = path.remoteEndpoint, case .ipv6(let address) = host, let interface = address.interface {
            return DiscoveryPolicy.isPeerToPeer(interface.name)
        }
        return path.availableInterfaces.contains { DiscoveryPolicy.isPeerToPeer($0.name) }
    }

    /// The interface a link-local address of the Mac is scoped to (the USB cable, AWDL, a Wi-Fi
    /// link-local address); nil for IPv4 and a global IPv6 address, which carry none.
    private static func scopedInterface(_ path: NWPath) -> NWInterface? {
        guard case .hostPort(let host, _)? = path.remoteEndpoint, case .ipv6(let address) = host else { return nil }
        return address.interface
    }

    /// Whether the path names the Mac by its IP address, as the connection's own path does. A path
    /// update of a connection to a Bonjour row can name the service instead, or nothing: that path
    /// describes the service's resolution, not the connection (DiscoveryPolicy.describesFlow).
    private static func namesAddress(_ path: NWPath) -> Bool {
        switch path.remoteEndpoint {
        case .hostPort(.ipv4, _)?, .hostPort(.ipv6, _)?: return true
        default: return false
        }
    }

    /// The interface this device's own address on the connection is on, when the path's local
    /// endpoint names one (either family): the session route's witness after the Mac's scope, for
    /// a connection whose remote address carries none (IPv4, a global IPv6 address).
    private static func localInterface(_ path: NWPath) -> NWInterface? {
        guard case .hostPort(let host, _)? = path.localEndpoint else { return nil }
        return host.interface
    }

    /// `route` after a reading of the session connection's path (DiscoveryPolicy.sessionRoute):
    /// `fresh` for a connection that has just come to carry the session (ready, or handed a move),
    /// which always counts, else a path update, which counts only when it describes the connection
    /// (DiscoveryPolicy.describesFlow: satisfied, and naming the Mac's IP address); any other update
    /// keeps the word. The witness: the Mac's scoped address, else this device's own address's
    /// interface, else the path's interfaces, each as the address or path itself types it. Main
    /// thread.
    private func setRoute(from path: NWPath?, fresh: Bool = false) {
        let describes = DiscoveryPolicy.describesFlow(fresh: fresh, hasAddress: path.map(Self.namesAddress) ?? false,
                                                      satisfied: path?.status == .satisfied)
        let scope = path.flatMap(Self.scopedInterface)
        let local = path.flatMap(Self.localInterface)
        let next = DiscoveryPolicy.sessionRoute(current: route, scope: scope.map(Self.policyInterface),
                                                local: local.map(Self.policyInterface),
                                                path: path?.availableInterfaces.map(Self.policyInterface) ?? [],
                                                describesFlow: describes)
        #if DEBUG
        // What the word was read from, or why an update was not read, to check it on a device (the
        // cable in and out).
        let interfaces = path.map { Self.listed($0.availableInterfaces) } ?? "none"
        if !describes, let path {
            let status = path.status == .satisfied ? "" : " (\(path.status))"
            let endpoint = Self.namesAddress(path) ? ""
                : path.remoteEndpoint.map { " without an address (for \($0))" } ?? " without an endpoint"
            print("session: kept \(route?.word ?? "no word"); ignored a path update\(status)\(endpoint): \(interfaces)")
        } else if fresh || next != route {
            let witness = scope.map { "the Mac's address on \(Self.listed([$0])); " }
                ?? local.map { "this device's address on \(Self.listed([$0])); " } ?? ""
            print("session: \(next?.word ?? "no word"), read from \(witness)path \(interfaces)")
        }
        #endif
        if next != route { route = next }
    }

    #if DEBUG
    /// Interfaces as the DEBUG console names them: "en2 (wiredEthernet), en0 (wifi)", or "none".
    private static func listed(_ interfaces: [NWInterface]) -> String {
        interfaces.isEmpty ? "none" : interfaces.map { "\($0.name) (\($0.type))" }.joined(separator: ", ")
    }
    #endif

    /// Keeps `route` in step with `c`'s path while `c` carries the session: a move's network
    /// connection only from its hand-over on, the direct one it replaced no longer. Only an update
    /// that describes the connection may change the word (`setRoute`): iPadOS also sends ones that
    /// describe a Bonjour row's resolution instead, naming the service rather than the Mac's address
    /// ("en0 (wifi), en0 (wifi)" for a session on the cable's en2, 2026-09-25), and those keep it;
    /// the DEBUG console logs each.
    /// An established TCP connection keeps its interface, so an update that counts rarely changes
    /// the word: a cable pulled mid-session strands the connection instead, and `followBestPath`
    /// moves the session to Wi-Fi, whose connection reads its own word at the hand-over. The same
    /// updates, and the connection's viability, say when its path is gone (`readPath`,
    /// `viabilityChanged`).
    private func followRoute(of c: NWConnection) {
        c.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self, self.connected, self.connection === c else { return }
                self.setRoute(from: path)
                self.readPath(path)
            }
        }
        c.viabilityUpdateHandler = { [weak self] viable in
            DispatchQueue.main.async {
                guard let self, self.connected, self.connection === c else { return }
                self.viabilityChanged(viable)
            }
        }
    }

    /// A remote dial's winner, already `.ready` and pinned (StreamClient+Remote): the session
    /// connection from now on. `connected` waits for its first window list. Main thread.
    func adopt(_ c: NWConnection, session s: Session) {
        if let pairing = s.dialPairing, !pairing.matches(savedMac(pairing.macID)) { c.cancel(); return }
        endBackgroundGrace()
        if let old = connection {
            connection = nil
            old.cancel()
        }
        if let pairing = s.dialPairing, !pairing.matches(savedMac(pairing.macID)) { c.cancel(); return }
        abandonMove()
        resetPath()      // a new session: what an old one knew of its path is moot
        sessionListed = false
        sessionHost = nil
        refusedListing = nil
        resetHomeMove()
        resetPointerFeed()   // the Mac has the pointer until this device's first input (Q6)
        // Away from home through a VPN or the internet: away's cover, its start and bounds (rule 2). By
        // address (a LAN address through the remote door) is home, as the Mac's AwayPolicy counts it.
        beginSoundSession(on: c, away: s.route.isRemote && s.route != .remote(.address))
        microphoneSessionStarted()
        session = s
        goodbye = nil
        // Its way in is its route line's (`remoteRoute`, at its first window list), never a link word.
        if route != nil { route = nil }
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .waiting:
                self.invalidateMacSignIn(on: c)
            case .failed(let e):
                print("connection failed: \(e)")
                self.connectionLost(c, error: e)
                c.cancel()
            case .cancelled:
                self.connectionLost(c)
            default:
                break
            }
        }
        // A remote path that stops being viable for 3 s is gone (the Wi‑Fi dropped, the VPN went
        // down): the ping timer reads this.
        c.viabilityUpdateHandler = { [weak self] viable in
            guard let self else { return }
            self.unviableSince = viable ? nil : (self.unviableSince ?? CACurrentMediaTime())
            if !viable { self.invalidateMacSignIn(on: c) }
        }
        // The winner is `.ready` already: its hello goes out before anything the session sends,
        // which only starts once it is `connection`.
        let paired = s.macID != nil
        if !s.route.isRemote {
            connectedDirectly = s.route == .direct
            setRoute(from: c.currentPath, fresh: true)
            followRoute(of: c)
        }
        sendHello(on: c, paired: paired)
        connection = c
        queue.async { [weak self] in
            self?.startMeasuring(c, remote: s.route.isRemote)
            self?.startReading(c, paired: paired)
        }
    }

    /// The user chose to leave. No reconnect. With tiles on, a saved Mac's picture is the last thing
    /// on screen: the Mac is asked for a keyframe first, every Mac as the picture's recovery asks, and
    /// the session ends when it comes or after 300 ms, whichever is first (ConnectionList.freshPicture);
    /// meanwhile the stream screen stays, and a second tap does nothing. A Mac from before kind 44 skips
    /// the ask: its picture is the keyframe kept, 300 ms later.
    private static let scopedBackgroundHoldSeconds: TimeInterval = 300
    private var scopedBackgroundHoldTimer: DispatchWorkItem?
    private var scopedBackgroundHoldUntil: Date?
    /// On `queue`: pause client-side liveness timeout while suspended in background hold.
    private var backgroundLivenessPaused = false

    var hasNearbyPairedMac: Bool {
        macs.contains { $0.route != .remote && ($0.macID != nil || $0.savedByName != nil) }
    }

    var hasActiveEmbeddedSession: Bool {
        session?.embeddedPeerID != nil || reconnect?.embeddedPeerID != nil
    }

    var hasScopedBackgroundHold: Bool {
        scopedBackgroundHoldUntil != nil
    }

    /// Hold a scoped share across a short app switch on iPad/iPhone for up to 5 minutes.
    /// Tells the Mac to pause capture immediately (avoiding the 4 s frame-drain drop), and
    /// disconnects cleanly after 5 minutes if the user does not return.
    func enterScopedBackgroundHold() {
        scopedThumbnails.removeAll()
        closeMacTerminal(preserveVisibility: true)
        fileReceiver.interrupt(reason: FileTransfer.CancelReason.background, preservingExport: true)
        fileSender.clear()
        guard hostScopedWindow, connected || connection != nil else { return }
        queue.async { [weak self] in self?.backgroundLivenessPaused = true }
        if connected {
            send(.goodbye, payload: Wire.encode(Goodbye(reason: "background")))
        }
        scopedBackgroundHoldTimer?.cancel()
        scopedBackgroundHoldUntil = Date().addingTimeInterval(Self.scopedBackgroundHoldSeconds)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.scopedBackgroundHoldUntil != nil else { return }
            self.disconnect()
        }
        scopedBackgroundHoldTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scopedBackgroundHoldSeconds, execute: work)
    }

    /// Returned to the foreground: resume capture on the live socket or reconnect within the 5-minute
    /// window so the Mac's matching background hold automatically resumes the same shared app.
    func leaveScopedBackgroundHold() {
        scopedBackgroundHoldTimer?.cancel()
        scopedBackgroundHoldTimer = nil
        let until = scopedBackgroundHoldUntil
        scopedBackgroundHoldUntil = nil
        resetLiveness()
        queue.async { [weak self] in self?.backgroundLivenessPaused = false }
        if let until, Date() >= until {
            if connected || connection != nil { disconnect() }
            return
        }
        if connected {
            send(.goodbye, payload: Wire.encode(Goodbye(reason: "foreground")))
            send(.keyframeRequest, payload: Data())
            return
        }
        if until != nil {
            _ = reconnectIfListed()
        }
    }

    func disconnect() {
        hideMacTerminalIntent()
        closeMacTerminal(preserveVisibility: true)
        fileSender.clear()
        pendingConnectionLink = nil
        scopedBackgroundHoldTimer?.cancel()
        scopedBackgroundHoldTimer = nil
        scopedBackgroundHoldUntil = nil
        guard freshPictureWait == nil else { return }
        if linkMove != nil { finishDisconnect(); return }
        clearMacSignIn()
        if session?.embeddedPeerID != nil { EmbeddedNetwork.shared.suppressAutomaticSelection() }
        switch freshPictureOnLeaving() {
        case .stored:
            finishDisconnect()
        case .ask:
            waitForFreshKeyframe(asked: true)
        case .awaitAsked:
            waitForFreshKeyframe(asked: false)
        }
    }

    func finishDisconnect(status: String = StreamClient.lookingOnNetwork) {
        if let move = moving, let candidate = move.checked,
           candidate.receipt.seal()?.reason == Goodbye.removed,
           let checked = currentLinkMove(move, candidate: candidate) {
            revokeLinkMovePairing(checked)
        }
        pendingConnectionLink = nil
        scopedBackgroundHoldTimer?.cancel()
        scopedBackgroundHoldTimer = nil
        scopedBackgroundHoldUntil = nil
        freshPictureWait = nil
        reconnect = nil
        cancelRemoteDial()
        let c = connection
        let maySendGoodbye = session?.dialPairing.map { $0.matches(savedMac($0.macID)) } ?? true
        let sendsGoodbye = hostScopedWindow || hostFileReceiveOffered || (c != nil && backgroundUploadSocket === c)
        let removed = replaceConnection(with: nil)
        if let c, sendsGoodbye, maySendGoodbye, !removed {
            let goodbye = StreamMessage(kind: .goodbye, timestamp: Date().timeIntervalSince1970,
                                        isKeyframe: false, payload: Wire.encode(Goodbye(reason: "disconnect")))
            c.send(content: goodbye.serialized(), completion: .contentProcessed { _ in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) { c.cancel() }
            })
        } else {
            c?.cancel()
        }
        tearDown(status: removed ? removalStatus : status)
        updateDiscovery()
    }

    /// Disconnect waiting for its keyframe (`waitForFreshKeyframe`): the wait's token. Main thread.
    private var freshPictureWait: Int?
    private var freshPictureToken = 0
    /// When the wait began (uptime), for the DEBUG line.
    private var freshPictureAskedAt: TimeInterval = 0

    /// What Disconnect does first for the tile's picture (ConnectionList.freshPicture). Main thread.
    private func freshPictureOnLeaving() -> ConnectionList.FreshPicture {
        guard !hostScopedWindow, connected, videoSize != .zero, let macID = session?.macID else { return .stored }
        let inFront = displayView.window?.windowScene?.activationState == .foregroundActive
        let takes = ConnectionList.takesPreview(style: connectionStyle, sceneActive: inFront, saved: savedMac(macID) != nil)
        let now = ProcessInfo.processInfo.systemUptime
        let decision = ConnectionList.freshPicture(takesPreview: takes, streaming: active != .none,
                                                   sinceLastAsk: keyframeRecovery.lastAsk.map { now - $0 },
                                                   askOut: keyframeRecovery.asked)
        #if DEBUG
        if takes, decision == .stored {
            let why = active == .none ? "nothing streams" : "the picture's recovery asked for one under 2 s ago, and it came"
            print("tiles: no keyframe asked for the picture of \(macID): \(why)")
        }
        #endif
        return decision
    }

    /// Asks the Mac for a keyframe (`asked`; else one the picture's recovery asked for is due) and
    /// ends the session when it comes or after `ConnectionList.freshKeyframeWait`. The wait is told of
    /// the keyframe on `queue` (`keyframeWanted`), set there before the ask goes out, so its answer
    /// cannot slip past it. Main thread.
    private func waitForFreshKeyframe(asked: Bool) {
        freshPictureToken += 1
        let token = freshPictureToken
        freshPictureWait = token
        freshPictureAskedAt = ProcessInfo.processInfo.systemUptime
        queue.async { self.keyframeWanted = token }
        if asked {
            sendKeyframeRequest()
            // The picture's recovery asks nothing more: the session ends within the wait, and its own
            // ask, due meanwhile while an interruption's keyframe is overdue, would come within the
            // Mac's second of this one and be refused (KeyframeRecovery keeps asks 2 s apart for that).
            keyframeAskWork?.cancel(); keyframeAskWork = nil
        }
        #if DEBUG
        print("tiles: \(asked ? "asked the Mac for a keyframe" : "waiting for the keyframe the picture's recovery asked for") "
              + "before the session ends, for the picture of \(session?.macID ?? "?"); at most \(Int(ConnectionList.freshKeyframeWait * 1000)) ms")
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + ConnectionList.freshKeyframeWait) { [weak self] in
            self?.freshKeyframeCame(token, timedOut: true)
        }
    }

    /// The keyframe Disconnect waited for came (it is kept already: `lastKeyframe`), or the wait ran
    /// out: the session ends now. Nothing when that wait is over (the session ended another way, or
    /// the other of the two came first). Main thread.
    private func freshKeyframeCame(_ token: Int, timedOut: Bool) {
        guard freshPictureWait == token else { return }
        queue.async { if self.keyframeWanted == token { self.keyframeWanted = nil } }
        #if DEBUG
        let ms = Int(((ProcessInfo.processInfo.systemUptime - freshPictureAskedAt) * 1000).rounded())
        print(timedOut ? "tiles: no keyframe in \(ms) ms; the picture from the one kept"
                       : "tiles: the keyframe came \(ms) ms after the ask; the picture from it")
        #endif
        finishDisconnect()
    }

    /// The tile's picture of `macID`: the keyframe kept (`lastKeyframe`), decoded off the main thread
    /// within ConnectionList.decodeBound (KeyframePicture), and kept when it lands while tiles are still
    /// on and the Mac still saved (ConnectionList.keepsDecodedPicture): `savePreview` puts it on the tile
    /// at once (the connect screen may be showing by then) and writes its JPEG. Nothing, and the old
    /// file stays, when no keyframe came, the decode fails or gives no answer in time, or the picture is
    /// black. From `tearDown`, whose next block on `queue` drops the keyframe. Main thread.
    private func takePreview(of macID: String) {
        queue.async { [weak self] in
            guard let kept = self?.lastKeyframe else {
                #if DEBUG
                print("tiles: no picture of \(macID) kept: no keyframe came in this session")
                #endif
                return
            }
            #if DEBUG
            let started = CACurrentMediaTime()
            #endif
            KeyframePicture.make(frame: kept.frame, parameterSets: kept.parameterSets, bound: ConnectionList.decodeBound) { result in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    #if DEBUG
                    let ms = Int(((CACurrentMediaTime() - started) * 1000).rounded())
                    #endif
                    switch result {
                    case .success(let picture):
                        guard ConnectionList.keepsDecodedPicture(style: self.connectionStyle, saved: self.savedMac(macID) != nil) else {
                            #if DEBUG
                            print("tiles: no picture of \(macID) kept: decoded in \(ms) ms, but the list is on or the Mac is no longer saved")
                            #endif
                            return
                        }
                        #if DEBUG
                        print("tiles: decoded the picture of \(macID) from its \(kept.frame.count / 1024) KB keyframe in \(ms) ms, \(picture.width)×\(picture.height)")
                        #endif
                        self.savePreview(UIImage(cgImage: picture, scale: ConnectionList.previewScale, orientation: .up), for: macID)
                    case .failure(let why):
                        #if DEBUG
                        print("tiles: no picture of \(macID) kept: \(why) (\(ms) ms); the old one stays")
                        #else
                        _ = why
                        #endif
                    }
                }
            }
        }
    }

    /// The connection ended: the Mac went away (host quit, Wi-Fi dropped, connection reset, a
    /// goodbye), or a remote dial's winner failed before its window list. `end` overrides what the
    /// error says (a message no Sill sends). A session at home whose connection ran over the cable
    /// goes on at once over a new one when it can (`rescue`); otherwise StreamClient+Remote decides
    /// the words and whether and how to reconnect (`endSession`). Any thread.
    func connectionLost(_ c: NWConnection, error: NWError? = nil, end: RemoteDialPolicy.End? = nil) {
        sound.scopedConnectionLost(ObjectIdentifier(c))
        // The direct connection of a move ended before its fence came back: nothing more of it can
        // reach the Mac, so what waited goes out on the network connection now. (A hold is left for
        // the move that carries the session on: SessionLink.release ends fences only.)
        if let released = link.release(c) { fenceEnded(c, released, why: "the direct connection closed") }
        DispatchQueue.main.async {
            guard self.connection === c else { return }   // stale callback from a connection we already replaced
            if self.reconnectingWindow {
                let tls = error.flatMap { RemoteTLS.status(of: $0) }
                let tlsRefused = tls.map { $0 != errSSLClosedAbort && $0 != errSSLClosedNoNotify } ?? false
                if self.goodbye != nil || end == .notSill || tlsRefused {
                    self.failWindowSelection()
                } else {
                    self.retryWindowSelection()
                }
                return
            }
            if self.hostScopedWindow {
                if self.reconnectForWindowSelection() { return }
                if self.session?.embeddedPeerID != nil { EmbeddedNetwork.shared.suppressAutomaticSelection() }
                let pendingInsert = self.scopedFieldInsertion.map { $0.outcome == nil } == true
                let pendingEdit = self.inlineFieldDraft?.hasChanges == true
                self.finishDisconnect(status: pendingEdit ? "The Mac disconnected before confirming the latest edit." : pendingInsert
                                      ? "The Mac disconnected before confirming the text insertion."
                                      : "The Mac ended sharing.")
                return
            }
            // A Disconnect waiting for its keyframe: the person's leave stands, with no reconnect.
            if self.freshPictureWait != nil { self.finishDisconnect(); return }
            // A move carries the session on (`rescue`), not when this device closed the connection
            // itself (`end`: a message no Sill sends): that one ends with the words it deserves.
            if self.sessionDead || (end == nil && self.rescue(from: c)) { return }
            self.endSession(error: error, end: end)
        }
    }

    /// The session is over, or a remote dial's winner failed before its window list: the words its
    /// end deserves and the reconnect, the network row, the Direct row, then a saved Mac's
    /// addresses (StreamClient+Remote's `sessionEnded`). From `connectionLost`, and when the move
    /// that was to carry a session whose connection had gone on did not (`moveEnded`,
    /// `followBestPath`). Main thread.
    private func endSession(error: NWError? = nil, end: RemoteDialPolicy.End? = nil) {
        if let owner = connection, finishIfOwnerRemoved(owner) { return }
        if freshPictureWait != nil { finishDisconnect(); return }    // a Disconnect waiting for its keyframe stands
        if let move = moving, let candidate = move.checked,
           currentLinkMove(move, candidate: candidate) != nil, let refusal = candidate.receipt.seal() {
            moving = nil
            move.connection.cancel()
            settleLinkMoveRefusal(move, candidate: candidate, goodbye: refusal, ownerEnding: true)
            return
        }
        let c = connection
        let closingPiP = !hostScopedWindow && c.map { $0 === pictureInPictureEnd?.connection } == true
        let waitsForForeground = appInBackground && (closingPiP || backgroundGraceActive)
        let backgroundSource: ReconnectSource?
        let lastWindow: WindowInfo?
        if case .window(let id) = active {
            lastWindow = windows.first { $0.id == id }
        } else {
            lastWindow = active == .none ? confirmedManualWindow : nil
        }
        if !closingPiP, connected, !hostScopedWindow, !manualSourceUnconfirmed, let pairing = currentMacTerminalPairing,
           lockWhy == nil, lockShade == nil, goodbye == nil, let lastWindow {
            backgroundSource = ReconnectSource(window: lastWindow, pairing: pairing)
        } else {
            backgroundSource = nil
        }
        if replaceConnection(with: nil) {
            c?.cancel()
            reconnect = nil
            tearDown(status: removalStatus)
            updateDiscovery()
            return
        }
        if waitsForForeground {
            // Fence the close callback and keep the normal goodbye and trust checks below.
            c?.cancel()
            cancelRemoteDial()
        }
        #if DEBUG
        if connected { print("session: over; back to the connect screen") }
        #endif
        sessionEnded(error: error, end: end, waitsForForeground: waitsForForeground, backgroundSource: backgroundSource)
    }

    /// The browse-results handlers reconnect when the Mac's Bonjour record comes back, and the
    /// reconnect looks again at its own due times. A record that never left (the host dropped us but
    /// kept running, or a Bonjour Sleep Proxy answers for a sleeping Mac) brings no browse event, so
    /// the reconnect also looks on this timer, 2, 4, 8, then every 10 s, for as long as it is wanted;
    /// whether a look dials is DiscoveryPolicy.redialRow's. Until 2026-10 the chain ended at its
    /// first look that dialled (issue #69). One chain at a time: a new one ends the last. Main thread.
    func scheduleReconnectRetry(after seconds: TimeInterval = 2) {
        reconnectRetryChain += 1
        retryReconnect(chain: reconnectRetryChain, after: seconds)
    }

    private func retryReconnect(chain: Int, after seconds: TimeInterval) {
        let delay = DiscoveryPolicy.retryDelay(seconds, jitter: .random(in: -1...1))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, chain == self.reconnectRetryChain, !self.connected, self.reconnect != nil else { return }
            self.reconnectIfListed()
            self.retryReconnect(chain: chain, after: min(seconds * 2, 10))
        }
    }

    /// Clears everything the session owned. `restartSearch` false for a remote dial whose winner
    /// never delivered its window list: the connect screen never left, and its Remote rows must not
    /// vanish for another 3 s. Main thread.
    func tearDown(status: String, restartSearch: Bool = true, preserveWindowSelection: Bool = false) {
        endBackgroundGrace()
        sessionOwnsPictureInPicture = false
        pictureInPictureEnd?.work.cancel()
        pictureInPictureEnd = nil
        clearMacSignIn()
        macSignInIssue = nil
        sound.sessionEnded()
        scopedAudioGrantChanged(nil)
        scopedMicrophoneGrantChanged(nil)
        // Picture in Picture shows nothing of a session that has ended: it stops (PictureInPicturePolicy.stops;
        // the reconnect runs when Sill comes back, as after any stay in the background).
        pictureInPicture.end(.sessionEnded, why: "the session ended (\(status))")
        // A recording ends with its session (RecordingPolicy.Ending.sessionEnded), its movie finished.
        stopRecording(.sessionEnded)
        abandonMove()
        resetPath()
        lastMoveAttempt = nil
        sessionListed = false
        sessionHost = nil
        refusedListing = nil
        resetHomeMove()
        // A saved Mac's tile shows its screen as the last session ended, kept only while tiles are on and
        // only from this session's own window in front (ConnectionList.takesPreview): the window's
        // scene, not the app, since one of two Sill windows can be behind while the app is active. The
        // picture is the session's last keyframe, decoded (KeyframePicture): never a snapshot of the
        // screen, where a device draws the video black. A Disconnect asked for a fresh one first; a
        // session lost or ended by the Mac gives the one kept.
        freshPictureWait = nil
        if !hostScopedWindow, connected, videoSize != .zero, let macID = session?.macID {
            let inFront = displayView.window?.windowScene?.activationState == .foregroundActive
            if ConnectionList.takesPreview(style: connectionStyle, sceneActive: inFront, saved: savedMac(macID) != nil) {
                takePreview(of: macID)
            } else {
                #if DEBUG
                print("tiles: no picture of \(macID) kept: \(connectionStyle), window in front \(inFront), saved \(savedMac(macID) != nil)")
                #endif
            }
        }
        // After the picture's keyframe was taken (the block above queued first): nothing of this
        // session's stream outlives it.
        queue.async {
            self.pipReader = nil
            self.pipProducer = nil
            self.pipCatalog = (.none, nil)
            self.onPiPSource?(nil, false)
            self.lastParameterSets = nil; self.lastKeyframe = nil; self.keyframeWanted = nil
            self.scopedFrameAdmission = nil
            self.incomingPictureScope = nil
            self.listedPictureScope = nil
            self.incomingMirrorInputPicture = nil
            self.listedMirrorInputPicture = nil
            self.pendingRememberWindowID = nil
            self.lastParameterSetsData = nil; self.framesSinceKeyframe = 0; self.lastAudioFormat = nil; self.recordingTap = nil
            self.pendingMove = nil; self.pendingCursorKind = nil; self.stopMeasuring()
        }
        firstListDeadline?.cancel()
        firstListDeadline = nil
        session?.embeddedBridge?.close()
        session = nil
        goodbye = nil
        notice = nil
        hostVersion = nil
        hostProtocol = nil
        scopedWindowSwitch = nil
        scopedFieldFocusOffered = false
        scopedFieldFocus = nil
        pendingScopedSwitch = nil
        scopedPictureScope = nil
        presentedMirrorInputPicture = nil
        mirrorFieldFocus = nil
        mirrorLatestTap = nil
        endScopedSlider(tapScope: nil, live: false)
        windowPicker = nil
        pickerDeniedUntil = nil
        pickerLastRequest.removeAll()
        windowPickerProblem = nil
        if !preserveWindowSelection { windowSelection = nil }
        hostTerminalInput = nil
        grantedScopedField = nil
        scopedFieldInsertDeadline?.cancel()
        scopedFieldInsertDeadline = nil
        scopedFieldInsertion = nil
        inlineFieldDeadline?.cancel()
        inlineFieldDeadline = nil
        inlineFieldDraft = nil
        inlineSupersededField = nil
        inlineFieldTarget = nil
        inlineFieldIssue = nil
        hostGestures = nil
        hostPinch = nil
        hostPencil = nil
        hostPointerTilt = nil
        hostKeyRepeat = nil
        hostRecordings = nil
        hostDesktopDisplays = nil
        hostDesktopDisplay = nil
        hostDesktopDisplayNames = nil
        desktopStepSentFrom = nil
        remoteRoute = nil
        macInfo = nil
        macInfoSaved = false
        macInfoVerified = nil
        macInfoAt = nil
        // Pair This iPad…'s ask was this session's: its window, if the Mac showed one, runs out.
        endOverlayAsk(withdraw: false)
        linkStats = nil
        recentRttMedians = []
        slowLink = false
        resetPointer()
        // A tour cut short by the session's end takes its pause with it, and a held pointer move.
        pointerMoveOwed = false
        inputPaused = false
        // After the pointer goes (hiding it re-sends the viewport 200 ms later): nothing of this
        // session's viewport may reach the next connection, which may already be dialling.
        forgetViewport()
        scopedScrollConnection = nil
        scopedDividerStroke = nil
        scopedDividerConnection = nil
        scopedDivider = nil
        cursorShape = nil
        presence.cursorIsAppOwn = false
        connected = false
        connectedDirectly = false
        route = nil
        // The network gets its first seconds again before a remembered Mac is looked for nearby; the
        // callers then run the policy (updateDiscovery).
        if restartSearch {
            searchingSince = ProcessInfo.processInfo.systemUptime
            askedNearby = false
        }
        lastAutoDesktop = nil            // the next connection starts on the Desktop again
        desktopRecheck?.cancel()           // and its re-check, if one waited, is this session's
        desktopRecheck = nil
        self.status = status
        macName = ""
        windows = []
        lockWhy = nil
        lockView = false
        lockShade = nil
        lockShadeExpiry?.cancel()
        lockShadeExpiry = nil
        queue.async { [weak self] in self?.lockListed = false; self?.offConsoleListed = false; self?.unlockWaitsForKeyframe = false }
        active = .none
        thumbnails = [:]
        icons = [:]
        apps = []
        videoSize = .zero
        hostScopedWindow = false
        hasNegotiatedViewerModes = false
        viewerModeState = nil
        clearMacDock()
        if windowSelection == nil { viewerModePicked = nil }
        viewerModePending = nil
        viewerModeRequest = nil
        viewerModeAttempt = nil
        mirrorControlRetirement = nil
        automaticMirrorControlAttemptedDisplay = nil
        viewerModeNotice = nil
        viewerModeNeedsTerminal = false
        // Clear decoder state and any PiP pause in order with already queued render work.
        let view = displayView
        queue.async {
            view.clear()
            view.setFrozen(false)
        }
        // Nor an interruption of its picture: the next session's starts afresh.
        keyframeRecovery = KeyframeRecovery()
        keyframeAskWork?.cancel()
        keyframeAskWork = nil
        lastKeyframeAskAt = nil
        // Nothing of a Mac's settings outlives its connection: the next one sends them afresh.
        settings.reset()
        soundAcrossMove = nil
        settingsProblem = nil
        connectedAt = nil
        settingsExpiry?.cancel()
        settingsExpiry = nil
        lastRttMaxMs = nil
        // Nor its menus: an open one says "Not connected.", the button goes, and the iPad's bar
        // loses the Mac's menus at its next rebuild.
        resetMenus()
        // Nor its microphone: the recording stops, nothing more is sent.
        microphoneSessionEnded()
        // Nor the clipboard's subscription, its chip or its note.
        resetClipboard()
    }

    /// The cover over the stream (a locked Mac, `LockedMac.Shade`): set, and "Unlocking…" given
    /// `LockedMac.unlockingTimeout` at most, should the picture not come back by itself. Main thread.
    private func lockShadeChanged(_ next: LockedMac.Shade?) {
        guard next != lockShade else { return }
        lockShade = next
        #if DEBUG
        print("lock: cover \(next.map { "\($0)" } ?? "none")")
        #endif
        lockShadeExpiry?.cancel()
        lockShadeExpiry = nil
        if next == nil { resumeDeferredSource() }
        guard next == .unlocking else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.lockShade == .unlocking else { return }
            self.lockShade = nil
            self.resumeDeferredSource()
            #if DEBUG
            print("lock: cover none (Unlocking… timed out after \(LockedMac.unlockingTimeout) s)")
            #endif
            self.queue.async { self.unlockWaitsForKeyframe = false }
        }
        lockShadeExpiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + LockedMac.unlockingTimeout, execute: work)
    }

    // MARK: - Client → host

    /// The person's pick (a thumbnail, Desktop, the Apps list): the host streams this source and
    /// answers with a fresh window list. It counts for the tour as something happening.
    func select(_ source: StreamSource) {
        noteAction()
        request(source)
    }

    /// The Desktop button: while the Desktop streams on a Mac with two stops or more, the Mac's next stop
    /// (kind 47, DesktopDisplays); else the Desktop picked, as before, which shows the stop the Mac keeps.
    /// Only the button: this device's own Desktop requests and a gesture's go through `select`, so nothing
    /// steps by itself. VoiceOver says where a step lands once the Mac's list shows it.
    func tapDesktop() {
        guard !hostScopedWindow else { return }
        guard DesktopDisplays.tapSendsNext(desktopStreams: active == .desktop, displays: hostDesktopDisplays,
                                           current: hostDesktopDisplay) else {
            select(.desktop)
            return
        }
        noteAction()
        beginManualSource(.nextDisplay(previous: hostDesktopDisplay))
    }

    /// The Desktop button as the Mac's stops have it now (DesktopDisplays.button): its label, its dots while
    /// the Desktop streams, VoiceOver's words and what a tap does.
    var desktopButton: DesktopDisplays.Button {
        DesktopDisplays.button(displays: hostDesktopDisplays, current: hostDesktopDisplay, names: hostDesktopDisplayNames,
                               desktopStreams: active == .desktop)
    }

    /// A window list's stops: the button follows them; after this device's own step, the first list that
    /// shows another stop (within 5 s) is said once by VoiceOver.
    private func desktopStopsChanged(_ list: WindowList) {
        if hostDesktopDisplays != list.desktopDisplays { hostDesktopDisplays = list.desktopDisplays }
        if hostDesktopDisplay != list.desktopDisplay { hostDesktopDisplay = list.desktopDisplay }
        if hostDesktopDisplayNames != list.desktopDisplayNames { hostDesktopDisplayNames = list.desktopDisplayNames }
        guard let sent = desktopStepSentFrom else { return }
        guard Date().timeIntervalSince(sent.at) < 5 else { desktopStepSentFrom = nil; return }
        guard let count = list.desktopDisplays, let shown = list.desktopDisplay, shown != sent.stop else { return }
        desktopStepSentFrom = nil
        UIAccessibility.post(notification: .announcement,
                             argument: DesktopDisplays.value(shown, of: count, names: list.desktopDisplayNames))
    }

    private func clearAutomaticSources() {
        queuedAutomaticSource = nil
        deferredAutomaticDesktopOwner = nil
        backgroundWindowToResume = nil
        resumeSource = nil
        closedWindowDesktop = nil
    }

    private func request(_ source: StreamSource) {
        guard !hostScopedWindow, !appInBackground, sceneInFront else { return }
        #if DEBUG
        if connection == nil {
            clearAutomaticSources()
            choicesSent += 1
            onCaretMayMove?()
            DispatchQueue.main.async { self.active = source }
            return
        }
        #endif
        switch source {
        case .none: break
        case .desktop: beginManualSource(.desktop)
        case .window(let id):
            if let window = windows.first(where: { $0.id == id }) { beginManualSource(.window(Self.manualIdentity(window))) }
        }
    }

    private func beginManualSource(_ choice: DiscoveryPolicy.ManualSourceChoice) {
        guard let owner = connection, manualSourceEligible(on: owner) else { return }
        onCaretMayMove?()
        guard connection === owner, manualSourceEligible(on: owner) else { return }
        clearAutomaticSources()
        clearPendingManualSource()
        manualInput.beginChoice()
        desktopRecheck?.cancel()
        desktopRecheck = nil
        choicesSent += 1
        manualSourceUnconfirmed = true
        confirmedManualWindow = nil
        lastUnconfirmedManualSource = nil
        let now = ProcessInfo.processInfo.systemUptime
        pendingManualSource = PendingManualSource(pairing: session?.dialPairing,
            intent: .init(choice: choice, owner: ObjectIdentifier(owner), now: now, missingWindowWait: missingWindowWait))
        resumeDeferredSource()
    }

    private var missingWindowWait: TimeInterval { 2 + Double(lastRttMaxMs ?? 0) / 1000 }

    private func manualSourceEligible(on owner: NWConnection) -> Bool {
        connected && !hostScopedWindow && !switchingWindow && !appInBackground
            && UIApplication.shared.applicationState == .active && sceneInFront
            && lockWhy == nil && lockShade == nil && goodbye == nil && macSignIn == nil
            && session?.dialPairing.map { $0.matches(savedMac($0.macID)) } != false
            && !link.removalRecorded(on: owner)
    }

    private static func manualIdentity(_ window: WindowInfo) -> DiscoveryPolicy.ManualWindow {
        .init(id: window.id, bundleID: window.bundleID, title: window.title)
    }

    private var manualActiveWindow: UInt32? {
        if case .window(let id) = active { return id }
        return nil
    }

    private func manualSourceCatalog(on owner: NWConnection) -> DiscoveryPolicy.ManualSourceCatalog? {
        guard sourceListOwner === owner, sessionListed, let sourceListReceipt else { return nil }
        return .init(owner: ObjectIdentifier(owner), activeWindow: manualActiveWindow, desktopActive: active == .desktop,
                     windows: windows.map(Self.manualIdentity),
                     display: hostDesktopDisplay, receivedAt: sourceListReceipt.receivedAt)
    }

    private func manualSourceCanContinue(_ pending: PendingManualSource, on owner: NWConnection) -> Bool {
        pending.pairing.map { session?.dialPairing == $0 && $0.matches(savedMac($0.macID)) }
            ?? (pending.intent.originalOwner == ObjectIdentifier(owner))
    }

    private func retireManualInput() {
        manualInput.discard(keepWaiting: pendingManualSource != nil)
        confirmedManualInput = nil
        queuedManualInput = nil
    }

    private func clearPendingManualSource(keepingConfirmedInput: Bool = false) {
        pendingManualSource = nil
        queuedManualSource = nil
        manualSourceWake?.work.cancel()
        manualSourceWake = nil
        if !keepingConfirmedInput { retireManualInput() }
    }

    private func drainManualInput() {
        guard let target = confirmedManualInput else { return }
        guard stillAllowsManualInput(target) else { retireManualInput(); return }
        guard !manualInput.packets.isEmpty else {
            retireManualInput()
            return
        }
        guard queuedManualInput == nil else { return }
        let token = UUID()
        queuedManualInput = token
        // Cleanup releases admitted on the network queue must go ahead of this batch.
        queue.async { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queuedManualInput == token else { return }
                self.queuedManualInput = nil
                guard self.stillAllowsManualInput(target), let receipt = self.sourceListReceipt else {
                    self.retireManualInput()
                    return
                }
                let gestures = TrackpadGestures.sending(switchOn: Self.gesturesOn, connected: self.connected,
                    hostGestures: self.hostGestures, generation: TrackpadGesture.generation, windowStreams: false)
                let packets = self.manualInput.packetsForRelease(gesturesAllowed: self.active == .desktop && gestures.send).map {
                    StreamMessage(kind: $0.kind, timestamp: Date().timeIntervalSince1970,
                                  isKeyframe: false, payload: $0.payload).serialized()
                }
                guard !packets.isEmpty else { self.retireManualInput(); return }
                // A newer network list or a hold can still beat main's checks. Keep the
                // batch here until that owner's accepted list or release revalidates it.
                guard self.link.sendManualInput(packets, on: target.owner, list: receipt) else { return }
                let keyboard = self.manualInput.packets.last(where: { $0.keyboard != nil })?.keyboard
                self.manualInput.delivered()
                self.confirmedManualInput = nil
                if let keyboard {
                    self.queue.async {
                        guard self.connection === target.owner else { return }
                        self.pointerNoteSent(keyboard)
                    }
                }
            }
        }
    }

    private func stillAllowsManualInput(_ target: ConfirmedManualInput) -> Bool {
        guard connection === target.owner, sourceListOwner === target.owner,
              choicesSent == target.choice, session?.dialPairing == target.pairing,
              manualSourceEligible(on: target.owner), !inputPaused, fileReceiver.export == nil,
              macTerminal == nil, active == target.source,
              ProcessInfo.processInfo.systemUptime < target.deadline else { return false }
        if target.source == .desktop { return hostDesktopDisplay == target.display }
        guard let window = target.window else { return false }
        return windows.contains { Self.manualIdentity($0) == window }
    }

    private func wakeManualSource(at time: TimeInterval) {
        guard manualSourceWake?.at != time else { return }
        manualSourceWake?.work.cancel()
        let generation = choicesSent
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.choicesSent == generation, self.manualSourceWake?.at == time else { return }
            self.manualSourceWake = nil
            self.resumeDeferredSource()
        }
        manualSourceWake = (time, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, time - ProcessInfo.processInfo.systemUptime), execute: work)
    }

    private func confirmManualSource() {
        manualSourceUnconfirmed = false
        if case .window(let id) = active {
            confirmedManualWindow = windows.first { $0.id == id }
        } else {
            confirmedManualWindow = nil
        }
        lastUnconfirmedManualSource = nil
        if manualInput.waitingForSource, let pending = pendingManualSource, let owner = connection,
           sourceListOwner === owner, manualSourceEligible(on: owner), active != .none {
            let target = ConfirmedManualInput(owner: owner, pairing: session?.dialPairing, choice: choicesSent,
                source: active, window: confirmedManualWindow.map(Self.manualIdentity),
                display: hostDesktopDisplay, deadline: pending.intent.deadline)
            confirmedManualInput = target
            clearPendingManualSource(keepingConfirmedInput: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, target.deadline - ProcessInfo.processInfo.systemUptime)) { [weak self] in
                guard let self, self.confirmedManualInput?.choice == target.choice else { return }
                self.retireManualInput()
            }
            drainManualInput()
        } else {
            clearPendingManualSource()
        }
    }

    /// Returns true while a manual choice owns source recovery.
    private func serviceManualSource() -> Bool {
        guard var pending = pendingManualSource else { return false }
        guard connected, let owner = connection, !hostScopedWindow, goodbye == nil,
              !link.removalRecorded(on: owner),
              manualSourceCanContinue(pending, on: owner) else {
            clearPendingManualSource()
            return false
        }
        let catalog = manualSourceCatalog(on: owner)
        let decision = pending.intent.decide(catalog, now: ProcessInfo.processInfo.systemUptime)
        pendingManualSource = pending
        switch decision {
        case .reflected:
            confirmManualSource()
            return false
        case .vanished, .noResult:
            // Observe a late positive result without keeping the send alive or blocking recovery.
            lastUnconfirmedManualSource = pending
            clearPendingManualSource()
            // If nothing streams, let the ordinary Desktop spacing run. An inactive viewer
            // can remember this fallback, but only its owning foreground scene can send it.
            if catalog != nil, active == .none, !Self.noAutoDesktop {
                switch DiscoveryPolicy.autoDesktop(watched: .nothing,
                    sinceLastAuto: sinceLastAutoDesktop, choseSinceLastAuto: false) {
                case .ask: deferredAutomaticDesktopOwner = owner
                case .askIn(let wait): recheckDesktop(in: wait)
                default: break
                }
            }
            return false
        case .wait(let until):
            wakeManualSource(at: until)
        case .send:
            wakeManualSource(at: pending.intent.deadline)
            if manualSourceEligible(on: owner), queuedManualSource == nil {
                orderManualSource(on: owner)
            }
        }
        return true
    }

    private func orderManualSource(on owner: NWConnection) {
        let token = UUID()
        let captured = automaticSourceContext(on: owner)
        queuedManualSource = token
        queue.async { [weak self] in
            self?.flushPendingMove()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queuedManualSource == token else { return }
                self.queuedManualSource = nil
                guard self.connection === owner, let catalog = self.manualSourceCatalog(on: owner),
                      let receipt = self.sourceListReceipt,
                      var pending = self.pendingManualSource,
                      captured.stillAllows(self.automaticSourceContext(on: owner),
                          eligible: self.manualSourceEligible(on: owner) && self.manualSourceCanContinue(pending, on: owner),
                          manual: true) else {
                    self.resumeDeferredSource()
                    return
                }
                guard pending.intent.decide(catalog, now: ProcessInfo.processInfo.systemUptime) == .send else {
                    self.resumeDeferredSource()
                    return
                }
                let kind: StreamMessageKind
                let payload: Data
                switch pending.intent.choice {
                case .desktop:
                    kind = .selectSource
                    payload = Wire.encode(StreamSource.desktop)
                case .window(let window):
                    kind = .selectSource
                    payload = Wire.encode(StreamSource.window(window.id))
                case .launch(let bundleID, _):
                    kind = .launchApp
                    payload = Wire.encode(LaunchApp(bundleID: bundleID))
                case .nextDisplay:
                    kind = .nextDisplay
                    payload = Data()
                }
                let message = StreamMessage(kind: kind, timestamp: Date().timeIntervalSince1970,
                                            isKeyframe: false, payload: payload)
                var sentAt: TimeInterval = 0
                let deadline = pending.intent.deadline
                guard self.link.sendOnCurrent(message.serialized(), connection: owner, list: receipt, beforeSend: {
                    sentAt = ProcessInfo.processInfo.systemUptime
                    return sentAt < deadline
                }) else { return }
                pending.intent.markSent(on: ObjectIdentifier(owner), at: sentAt)
                self.pendingManualSource = pending
                if kind == .nextDisplay { self.desktopStepSentFrom = (self.hostDesktopDisplay, Date()) }
            }
        }
    }

    private func askForDesktopByItself() {
        guard !hostScopedWindow, !Self.noAutoDesktop, pendingManualSource == nil,
              let owner = connection, sourceListOwner === owner else { return }
        deferredAutomaticDesktopOwner = owner
        resumeDeferredSource()
    }

    private func closedWindowIsListed(_ recovery: DiscoveryPolicy.ClosedWindowDesktop) -> Bool {
        windows.contains { recovery.matches(Self.manualIdentity($0)) }
    }

    private func updateClosedWindowDesktop(on owner: NWConnection, previous: StreamSource, previousWindow: WindowInfo?) {
        guard active == .none, !hostScopedWindow, pendingManualSource == nil else {
            closedWindowDesktop = nil
            return
        }
        let ownerID = ObjectIdentifier(owner)
        let watchedWindow: UInt32?
        let identity: DiscoveryPolicy.ManualWindow?
        if let resume = resumeSource, resume.owner === owner, case .window(let window) = resume.source {
            watchedWindow = window.id
            identity = window
        } else if let resume = backgroundWindowToResume, resume.owner === owner,
                  currentMacTerminalPairing == resume.previous.pairing {
            watchedWindow = resume.previous.window.id
            identity = Self.manualIdentity(resume.previous.window)
        } else if case .window(let id) = previous {
            watchedWindow = id
            identity = previousWindow.map(Self.manualIdentity)
        } else {
            watchedWindow = nil
            identity = nil
        }
        if let watchedWindow {
            if closedWindowDesktop?.window != watchedWindow
                || closedWindowDesktop?.applies(on: ownerID, choices: choicesSent) != true {
                closedWindowDesktop = .init(owner: ownerID, window: watchedWindow, choices: choicesSent, identity: identity)
            } else if closedWindowDesktop?.identity == nil {
                closedWindowDesktop?.identity = identity
            }
        }
        guard let recovery = closedWindowDesktop, recovery.applies(on: ownerID, choices: choicesSent) else {
            closedWindowDesktop = nil
            return
        }
        if closedWindowDesktop?.observe(listed: closedWindowIsListed(recovery)) == true {
            deferredAutomaticDesktopOwner = nil
            queuedAutomaticSource = nil
        }
    }

    private func recheckClosedWindowDesktop(sinceLastAuto: TimeInterval) {
        guard let owner = connection, let recovery = closedWindowDesktop,
              recovery.applies(on: ObjectIdentifier(owner), choices: choicesSent) else { return }
        if recovery.permitsDesktop(on: ObjectIdentifier(owner), choices: choicesSent,
                                   listed: closedWindowIsListed(recovery), now: .now()) {
            askForDesktopByItself()
        } else if let deadline = closedWindowDesktop?.schedule(now: .now(), spaceGrace: missingWindowWait,
                                                                sinceLastAuto: sinceLastAuto) {
            armClosedWindowDesktopWake(on: owner, at: deadline)
        }
    }

    private func armClosedWindowDesktopWake(on owner: NWConnection, at deadline: DispatchTime) {
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            guard let self, let current = self.closedWindowDesktop, current.deadline == deadline,
                  self.connection === owner, self.sourceListOwner === owner, self.connected, self.active == .none,
                  current.permitsDesktop(on: ObjectIdentifier(owner), choices: self.choicesSent,
                    listed: self.closedWindowIsListed(current), now: .now()) else { return }
            self.askForDesktopByItself()
        }
    }

    private func automaticSource(on owner: NWConnection) -> MovedSource? {
        func listed(_ expected: DiscoveryPolicy.ManualWindow) -> Bool {
            return windows.contains { Self.manualIdentity($0) == expected }
        }
        func desktop() -> MovedSource? {
            if let recovery = closedWindowDesktop,
               !recovery.permitsDesktop(on: ObjectIdentifier(owner), choices: choicesSent,
                                        listed: closedWindowIsListed(recovery), now: .now()) {
                return nil
            }
            let remaining = DiscoveryPolicy.remainingAutoDesktopSpacing(sinceLastAuto: sinceLastAutoDesktop)
            if remaining > 0 {
                recheckDesktop(in: remaining)
                return nil
            }
            return .desktop
        }
        if let resume = backgroundWindowToResume, resume.owner === owner,
           currentMacTerminalPairing == resume.previous.pairing, listed(Self.manualIdentity(resume.previous.window)) {
            return .window(Self.manualIdentity(resume.previous.window))
        }
        if let resume = resumeSource, resume.owner === owner {
            if case .window(let window) = resume.source, listed(window) { return .window(window) }
            return desktop()
        }
        guard deferredAutomaticDesktopOwner === owner, !Self.noAutoDesktop else { return nil }
        return desktop()
    }

    private var automaticSourceEligible: Bool {
        !appInBackground && UIApplication.shared.applicationState == .active && sceneInFront
            && lockWhy == nil && lockShade == nil && goodbye == nil
            && !hostScopedWindow && !switchingWindow && active == .none && pendingManualSource == nil
            && session?.dialPairing.map({ $0.matches(savedMac($0.macID)) }) != false
    }

    private func automaticSourceContext(on owner: NWConnection) -> DiscoveryPolicy.AutomaticSourceContext {
        .init(owner: ObjectIdentifier(owner), listRevision: sourceListRevision, choices: choicesSent,
              manualChoicePending: pendingManualSource != nil)
    }

    /// Keep an unsent selection as intent on main. The network queue only orders prior input.
    /// After that barrier, the current scene, pairing, list and socket decide whether bytes go out.
    @discardableResult
    private func resumeDeferredSource() -> Bool {
        drainManualInput()
        if serviceManualSource() { return true }
        guard connected, sessionListed, let owner = connection, sourceListOwner === owner else { return false }
        guard pendingManualSource == nil else { return false }
        if active != .none || hostScopedWindow || lockWhy != nil || goodbye != nil {
            clearAutomaticSources()
            return false
        }
        guard automaticSource(on: owner) != nil else { return false }
        guard automaticSourceEligible, queuedAutomaticSource == nil else { return true }
        let token = UUID()
        let captured = automaticSourceContext(on: owner)
        queuedAutomaticSource = token
        onCaretMayMove?()
        queue.async { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queuedAutomaticSource == token else { return }
                self.queuedAutomaticSource = nil
                guard self.connected, self.sessionListed, let current = self.connection, self.sourceListOwner === current,
                      captured.stillAllows(self.automaticSourceContext(on: current), eligible: self.automaticSourceEligible),
                      let choice = self.automaticSource(on: owner), let receipt = self.sourceListReceipt else {
                    self.resumeDeferredSource()
                    return
                }
                let packet = StreamMessage(kind: .selectSource, timestamp: Date().timeIntervalSince1970,
                                           isKeyframe: false, payload: Wire.encode(choice.streamSource)).serialized()
                guard self.link.sendOnCurrent(packet, connection: owner, list: receipt) else { return }
                self.clearAutomaticSources()
                self.confirmedManualWindow = nil
                self.lastUnconfirmedManualSource = nil
                self.manualSourceUnconfirmed = false
                self.choicesSent += 1
                switch choice {
                case .window(let window):
                    self.closedWindowDesktop = .watching(window, on: ObjectIdentifier(owner), choices: self.choicesSent)
                case .desktop:
                    self.desktopRecheck?.cancel()
                    self.desktopRecheck = nil
                    self.lastAutoDesktop = ProcessInfo.processInfo.systemUptime
                    self.choicesAtLastAuto = self.choicesSent
                }
            }
        }
        return true
    }

    /// One re-check when the spacing ends (DiscoveryPolicy's `askIn`): a list within it still said
    /// nothing streams after this device's own Desktop request (on 2026-10-28 the Mac could not start
    /// it, and nothing asked again). Due, it asks only while nothing streams still, the person chose
    /// nothing and no other automatic request went out (`autoDesktopRecheck`); that request starts its
    /// own spacing and, if it brings no stream either, its own re-check: every 10 s, never faster.
    private func recheckDesktop(in wait: Double) {
        guard desktopRecheck == nil, let owner = connection else { return }   // one re-check a spacing
        let choices = choicesSent, last = lastAutoDesktop
        #if DEBUG
        print("session: nothing streams after this device's Desktop request; asking again in \(String(format: "%.1f", wait)) s, when the 10 s spacing ends")
        #endif
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.connection === owner else { return }
            self.desktopRecheck = nil
            guard self.connected,
                  DiscoveryPolicy.autoDesktopRecheck(nothingStreams: self.active == .none, choseSince: self.choicesSent != choices,
                                                     askedSince: self.lastAutoDesktop != last) else { return }
            #if DEBUG
            print("session: still nothing streams 10 s after this device's Desktop request; asking for it again")
            #endif
            self.askForDesktopByItself()
        }
        desktopRecheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// The bar's long-press menu: close, minimize or full-screen a window on the Mac.
    func command(_ action: WindowCommand.Action, window id: UInt32) {
        guard !hostScopedWindow, !manualInputWaiting else { return }
        noteAction()
        onCaretMayMove?()
        sendAfterInput(.windowCommand, Wire.encode(WindowCommand(id: id, action: action)))
    }

    // MARK: Bar order

    /// `windows` in the device's arrangement: arranged ones first, the rest in the host's order.
    var orderedWindows: [WindowInfo] {
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let arranged = windowOrder.compactMap { byID[$0] }
        let rest = windows.filter { !windowOrder.contains($0.id) }
        return arranged + rest
    }

    /// Moves a window to `index` of the arranged bar (a drag in progress). Main thread.
    func moveWindow(_ id: UInt32, to index: Int) {
        noteAction()
        var order = orderedWindows.map(\.id)
        guard let from = order.firstIndex(of: id), index >= 0, index < order.count, from != index else { return }
        order.remove(at: from)
        order.insert(id, at: index)
        windowOrder = order
    }

    /// Saves the arrangement for this Mac (called when a drag ends). Stale ids are kept: a window
    /// that comes back keeps its place; the list is capped so it cannot grow without bound.
    func persistWindowOrder() {
        guard !macName.isEmpty else { return }
        let live = Set(windows.map(\.id))
        let kept = windowOrder.filter { live.contains($0) } + windowOrder.filter { !live.contains($0) }
        windowOrder = Array(kept.prefix(64))
        UserDefaults.standard.set(windowOrder.map { Int($0) }, forKey: Self.orderKey(for: macName))
    }

    private func loadWindowOrder() {
        let saved = UserDefaults.standard.array(forKey: Self.orderKey(for: macName)) as? [Int] ?? []
        windowOrder = saved.map { UInt32(truncatingIfNeeded: $0) }
    }

    private static func orderKey(for mac: String) -> String { "Sill.windowOrder." + mac }

    /// Ask the host to launch an installed app; the host selects its first window itself.
    func launch(bundleID: String) {
        noteAction()
        beginManualSource(.launch(bundleID: bundleID, previousWindow: manualActiveWindow))
    }

    /// Send one input event to the Mac. Safe to call from the main thread; the work hops to the
    /// network queue, which is serial, so the host sees events in the order they were produced.
    ///
    /// Each event is its own small TCP message (noDelay is on), which is fine at click and keystroke
    /// rates. Pointer moves are not: a Pencil drag reports at 120+ Hz, so moves are coalesced to one
    /// every 8 ms, keeping only the latest position — an intermediate cursor position is worthless
    /// once a newer one exists, and queuing them would add latency to everything behind them.
    /// Nothing else is ever dropped, and a down/up/scroll/text/key first flushes any move still
    /// waiting, so the cursor is always where it should be before the button goes down.
    /// A kind 220 request. The sheet signs with the Secure Enclave key, or the reply is a decline.
    func receiveApproval(_ data: Data) {
        guard let parsed = ApprovalCodec.parseFrame(data), parsed.op == .request,
              ApprovalCodec.parseApprove(parsed.body) != nil else { return }
        let macID = session?.macID ?? ""
        let comparison = ApprovalKey.spki(macID: macID).map { ApprovalCompare.code(challenge: parsed.body, spki: $0) } ?? "------"
        approvalHandled = Data()
        phoneApproval = PhoneApprovalRequest(id: parsed.requestID, challenge: parsed.body, comparison: comparison)
    }

    func approvePhone(_ request: PhoneApprovalRequest) {
        guard phoneApproval?.id == request.id, approvalHandled != request.id else { return }
        approvalHandled = request.id
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        let signature: Data?
        if let macID = session?.macID, let key = ApprovalKey.load(macID: macID) {
            signature = ApprovalClient.sign(challenge: request.challenge, key: key, now: now, memory: &approvalNonce)
        } else {
            signature = nil
        }
        if let signature {
            sendApproval(.approve, id: request.id, body: signature)
        } else {
            sendApproval(.decline, id: request.id, body: Data())
        }
        phoneApproval = nil
    }

    func declinePhone(_ request: PhoneApprovalRequest) {
        guard phoneApproval?.id == request.id, approvalHandled != request.id else { return }
        approvalHandled = request.id
        sendApproval(.decline, id: request.id, body: Data())
        phoneApproval = nil
    }

    /// Called from StreamScreen.onAppear. ContentView hides its sheet while this count is above zero.
    func approvalPresenterAppeared() {
        approvalPresenterCount += 1
    }

    func approvalPresenterDisappeared() {
        approvalPresenterCount = max(0, approvalPresenterCount - 1)
    }

    /// A swipe on ContentView's sheet. Ignored while StreamScreen is the presenter, so a move does not decline.
    func approvalBindingDismissed() {
        guard let current = phoneApproval, approvalHandled != current.id, approvalPresenterCount == 0 else { return }
        declinePhone(current)
    }

    private func sendApproval(_ op: ApprovalOp, id: Data, body: Data) {
        guard let frame = ApprovalCodec.encodeFrame(op: op, requestID: id, body: body) else { return }
        send(.approval, payload: frame)
    }

    /// Any client → host message. Extensions (viewport, client stats) use this; frames never go this way.
    func send(_ kind: StreamMessageKind, payload: Data) {
        let message = StreamMessage(kind: kind, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: payload)
        link.send(message.serialized())
    }

    func sendInput(_ event: InputEvent) {
        if hostScopedWindow {
            if case .text(let s) = event {
                if terminalInputAvailable, let startedAt = connectedAt {
                    sendTerminalStreamText(s, to: active, sessionStartedAt: startedAt)
                }
                return
            }
            if case .key = event, scopedFieldTarget != nil || inlineFieldTarget != nil { return }
        }
        sendInput(event, byPerson: true)
    }

    func sendFocusedFieldInput(_ event: InputEvent, hint: ScopedFieldFocus, manual: Bool) {
        guard let grant = liveInputGrantToken, scopedFieldFocusReady, scopedFieldFocus == hint,
              let owner = connection, let payload = hint.encodeInput(event, manual: manual) else { return }
        lastInputAt = ProcessInfo.processInfo.systemUptime
        lastPersonInputAt = lastInputAt
        DeviceIdleTimer.shared.used()
        let message = StreamMessage(kind: .input, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: payload)
        queue.async { [weak self] in
            guard let self, self.connection === owner else { return }
            self.flushPendingMove()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.connection === owner, self.liveInputGrantToken == grant,
                      self.scopedFieldFocusReady, self.scopedFieldFocus == hint else { return }
                _ = self.link.sendOnCurrent(message.serialized(), connection: owner)
            }
        }
    }

    /// Routes direct iPad software keyboard typing (including Backspace, Return, Tab, and dictation)
    /// into an approved iTerm2 session.
    private func sendTerminalStreamText(_ text: String, to source: StreamSource, sessionStartedAt: Date) {
        var chunk = ""
        func flushChunk() {
            guard !chunk.isEmpty else { return }
            _ = sendTerminalText(chunk, to: source, sessionStartedAt: sessionStartedAt)
            chunk = ""
        }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x08, 0x7F:
                flushChunk()
                sendTerminalKey(HIDKey.deleteBackward, modifiers: [], to: source, sessionStartedAt: sessionStartedAt)
            case 0x0A, 0x0D:
                flushChunk()
                sendTerminalKey(HIDKey.returnOrEnter, modifiers: [], to: source, sessionStartedAt: sessionStartedAt)
            case 0x09:
                flushChunk()
                sendTerminalKey(HIDKey.tab, modifiers: [], to: source, sessionStartedAt: sessionStartedAt)
            default:
                chunk.unicodeScalars.append(scalar)
            }
        }
        flushChunk()
    }

    func makeScopedScrollInput() -> ScopedScrollInput? {
        guard let owner = connection, let startedAt = connectedAt, case .window = active,
              acceptsScopedWindowInput else { return nil }
        let source = active
        let scope = scopedWindowSwitch
        let continuous = scopedScrollConnection === owner
        var valid = true
        return ScopedScrollInput(continuous: continuous) { [weak self, weak owner] event in
            guard valid, let self, let owner, self.connection === owner,
                  owner.state == .ready, self.active == source, self.scopedWindowSwitch == scope, self.connectedAt == startedAt,
                  self.acceptsScopedWindowInput, (self.scopedScrollConnection === owner) == continuous else {
                valid = false
                return false
            }
            self.sendInput(event, byPerson: true, scopedInputOwner: owner)
            return true
        }
    }

    private var acceptsScopedWindowInput: Bool {
        hostScopedWindow && connected && sceneInFront && lockWhy == nil && lockShade == nil
            && !switchingWindow && !inputPaused
    }

    private func updateScopedDivider(_ divider: ScopedDivider?, from owner: NWConnection) {
        let advertisingOwner = divider == nil ? nil : owner
        if scopedDividerConnection !== advertisingOwner || scopedDivider?.token != divider?.token {
            scopedDividerStroke = nil
            scopedDividerEpoch &+= 1
            scopedDividerConnection = advertisingOwner
        }
        if scopedDivider != divider { scopedDivider = divider }
    }

    func makeScopedDividerInput(_ divider: ScopedDivider) -> ((ScopedDividerDrag) -> Bool)? {
        guard acceptsScopedWindowInput, scopedWindowSwitch == scopedPictureScope,
              case .window = active, let owner = scopedDividerConnection,
              connection === owner, scopedDivider == divider, let startedAt = connectedAt else { return nil }
        let source = active
        let epoch = scopedDividerEpoch
        return { [weak self, weak owner] drag in
            guard let self, let owner, self.connection === owner, self.scopedDividerConnection === owner,
                  self.active == source, self.connectedAt == startedAt, self.scopedDivider?.token == divider.token,
                  self.scopedDividerEpoch == epoch else { return false }
            if drag.phase == .cancel {
                guard self.scopedDividerStroke?.stroke == drag.stroke else { return false }
                self.cancelScopedDivider()
                return true
            }
            guard self.acceptsScopedWindowInput, self.scopedWindowSwitch == self.scopedPictureScope else {
                if self.scopedDividerStroke?.stroke == drag.stroke { self.cancelScopedDivider() }
                return false
            }
            if drag.phase == .begin {
                guard self.scopedDividerStroke == nil else { return false }
            } else {
                guard self.scopedDividerStroke?.stroke == drag.stroke else { return false }
            }
            guard self.sendScopedDivider(drag, to: owner) else { return false }
            self.scopedDividerStroke = drag.phase == .end ? nil : drag
            self.lastInputAt = ProcessInfo.processInfo.systemUptime
            self.lastPersonInputAt = self.lastInputAt
            self.noteAction()
            return true
        }
    }

    private func cancelScopedDivider() {
        scopedDividerEpoch &+= 1
        guard let drag = scopedDividerStroke else { return }
        scopedDividerStroke = nil
        guard let owner = scopedDividerConnection, connection === owner, scopedDivider?.token == drag.token else { return }
        let cancel = ScopedDividerDrag(token: drag.token, stroke: drag.stroke, phase: .cancel,
                                      x: drag.x, y: drag.y, delta: drag.delta)
        _ = sendScopedDivider(cancel, to: owner)
    }

    private func sendScopedDivider(_ drag: ScopedDividerDrag, to owner: NWConnection) -> Bool {
        let message = StreamMessage(kind: .scopedDividerDrag, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(drag))
        return link.sendOnCurrent(message.serialized(), connection: owner)
    }

    /// UIKit already resolved this hardware character. iTerm has its own text sink.
    /// A Virtual Desktop ISO fallback belongs to the exact catalog that was on screen.
    func sendScopedHardwareText(_ text: String, isoFallback: Bool) -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        if terminalInputAvailable, let startedAt = connectedAt {
            return sendTerminalText(text, to: active, sessionStartedAt: startedAt)
        }
        guard isoFallback, let owner = connection, virtualDesktopConnection === owner,
              sourceListOwner === owner, let receipt = sourceListReceipt, case .window = active,
              acceptsScopedWindowInput, liveInputGrantToken != nil else { return false }
        sendInput(.text(text), byPerson: true, scopedInputOwner: owner, list: receipt)
        return true
    }

    @discardableResult
    func sendTerminalText(_ text: String, to source: StreamSource, sessionStartedAt: Date) -> Bool {
        guard terminalInputAvailable, active == source, connectedAt == sessionStartedAt,
              !inputPaused, TerminalDraft.canSend(text) else { return false }
        sendInput(.text(text), byPerson: true)
        return true
    }

    @discardableResult
    func insertScopedFieldText(_ text: String, into target: ScopedFieldTarget) -> Bool {
        guard fileReceiver.export == nil, macTerminal == nil, !scopedSecureFocused, scopedFieldTarget == target, scopedFieldInsertion?.target != target, sceneInFront,
              !inputPaused, ScopedFieldEdit.isValidText(text) else { return false }
        noteAction()
        scopedFieldInsertion = ScopedFieldInsertion(target: target)
        let edit = ScopedFieldEdit(token: target.token, text: text)
        let message = StreamMessage(kind: .scopedFieldEdit, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(edit))
        guard link.sendOnCurrent(message.serialized(), connection: target.connection) else {
            finishScopedFieldInsertion(target: target, outcome: .refused)
            return false
        }
        let deadline = DispatchWorkItem { [weak self] in
            self?.finishScopedFieldInsertion(target: target, outcome: .unknown)
        }
        scopedFieldInsertDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: deadline)
        return true
    }

    private func finishScopedFieldInsertion(target: ScopedFieldTarget, outcome: ScopedFieldEditReply.Outcome) {
        guard let attempt = scopedFieldInsertion, attempt.target == target, attempt.outcome == nil else { return }
        scopedFieldInsertDeadline?.cancel()
        scopedFieldInsertDeadline = nil
        scopedFieldInsertion = ScopedFieldInsertion(target: target, outcome: outcome)
    }

    private func updateInlineField(_ grant: InlineFieldGrant?, source: StreamSource, connection: NWConnection,
                                   paired: Bool = false) {
        inlineFieldMultiline = grant?.multiline ?? true
        inlineFieldLiteralInput = paired && grant?.literalInput == InlineFieldGrant.literalInputGeneration
        let backspaceEnabled = paired && grant?.backspace == InlineFieldEdit.backspaceGeneration
        let submitEnabled = paired && grant?.submit == InlineFieldEdit.submitGeneration && !inlineFieldMultiline
        var target: ScopedFieldTarget?
        if let grant, InlineFieldEdit.isValidToken(grant.token), let startedAt = connectedAt {
            let candidate = ScopedFieldTarget(token: grant.token, source: source, startedAt: startedAt, connection: connection)
            if candidate == inlineFieldTarget {
                if inlineFieldDraft?.backspaceEnabled != backspaceEnabled || inlineFieldDraft?.submitEnabled != submitEnabled {
                    objectWillChange.send()
                    inlineFieldDraft?.backspaceEnabled = backspaceEnabled
                    inlineFieldDraft?.submitEnabled = submitEnabled
                }
                return
            }
            if grant.revision == 0 { target = candidate }
        }
        guard inlineFieldTarget != target else { return }
        if inlineFieldDraft?.hasChanges == true {
            inlineFieldIssue = inlineFieldDraft?.inFlight == nil ? .refused : .unknown
        }
        inlineFieldDeadline?.cancel()
        inlineFieldDeadline = nil
        inlineFieldDraft = target == nil ? nil : InlineFieldDraft(revision: 0, backspaceEnabled: backspaceEnabled,
                                                                  submitEnabled: submitEnabled)
        inlineFieldTarget = target
    }

    func commitInlineFieldText(_ text: String, into target: ScopedFieldTarget, deletingBeforeSegment: Bool,
                               submitting: Bool = false) {
        guard fileReceiver.export == nil, !scopedSecureFocused, inlineFieldCanEdit, inlineFieldTarget == target, sceneInFront, !inputPaused,
              !deletingBeforeSegment || inlineFieldBackspaceEnabled,
              !submitting || inlineFieldSubmitEnabled else { return }
        let text = InlineFieldEdit.normalized(text)
        guard InlineFieldEdit.isValidText(text, multiline: inlineFieldMultiline) else {
            inlineFieldDraft?.stage(nil)
            if inlineFieldIssue != .invalidText { inlineFieldIssue = .invalidText }
            return
        }
        inlineFieldDraft?.stage(text, deletingBeforeSegment: deletingBeforeSegment, submitting: submitting)
        if inlineFieldIssue != nil { inlineFieldIssue = nil }
        sendInlineFieldEdit(to: target)
    }

    private func sendInlineFieldEdit(to target: ScopedFieldTarget) {
        guard fileReceiver.export == nil, !scopedSecureFocused, inlineFieldCanEdit, inlineFieldTarget == target, sceneInFront, !inputPaused,
              let edit = inlineFieldDraft?.nextEdit(token: target.token) else { return }
        noteAction()
        let message = StreamMessage(kind: .inlineFieldEdit, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(edit))
        guard link.sendOnCurrent(message.serialized(), connection: target.connection) else {
            stopInlineField(.refused)
            return
        }
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.inlineFieldTarget == target, self.inlineFieldDraft?.inFlight == edit else { return }
            self.stopInlineField(.unknown)
        }
        inlineFieldDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: deadline)
    }

    private func receiveInlineFieldReply(_ reply: InlineFieldEditReply, connection: NWConnection) {
        guard inlineFieldCanEdit, let target = inlineFieldTarget, target.connection === connection,
              let outcome = inlineFieldDraft?.apply(reply) else { return }
        inlineFieldDeadline?.cancel()
        inlineFieldDeadline = nil
        switch outcome {
        case .applied: sendInlineFieldEdit(to: target)
        case .refused: stopInlineField(.refused)
        case .unknown: stopInlineField(.unknown)
        }
    }

    private func stopInlineField(_ issue: InlineFieldIssue) {
        inlineFieldDeadline?.cancel()
        inlineFieldDeadline = nil
        inlineFieldDraft = nil
        inlineFieldIssue = issue
    }

    func sendTerminalKey(_ usage: UInt16, modifiers: KeyModifiers, to source: StreamSource, sessionStartedAt: Date) {
        guard terminalInputAvailable, active == source, connectedAt == sessionStartedAt, !inputPaused else { return }
        KeyChord.press(usage, with: modifiers).forEach(sendInput)
    }

    /// `byPerson` false: the device's own input (its pointer's move to a new frame's middle), which
    /// the device's auto-lock hold does not count as the person's use.
    private func sendInput(_ event: InputEvent, byPerson: Bool, scopedInputOwner: NWConnection? = nil,
                           list: ViewerWindowListReceipt? = nil) {
        guard !inputPaused, fileReceiver.export == nil else { return }
        // A two-finger pinch or turn for the Mac goes only to a Mac whose window list says it takes it
        // (`pinch`, PinchRouting): an older Mac could not decode it. The surfaces ask first; this is the last word.
        switch event {
        case .magnify, .rotate: guard PinchRouting.macTakes(hostPinch) else { return }
        default: break
        }
        if appInBackground || !sceneInFront {
            // A view leaving the foreground may still owe a release for an already-held input.
            switch event {
            case .pointer(.leftUp, _, _, _), .pointer(.rightUp, _, _, _), .key(_, false, _),
                 .scrollGesture(.ended, _, _), .scrollGesture(.momentumEnded, _, _),
                 .magnify(.ended, _, _, _), .rotate(.ended, _, _, _): break
            default: return
            }
        }
        if macTerminal != nil {
            switch event {
            case .key, .text, .terminalShortcut: return
            default: break
            }
        }
        if hostScopedWindow {
            guard case .window = active, sceneInFront, lockWhy == nil, !switchingWindow else { return }
        }
        let scope = scopedWindowSwitch
        guard scope == nil || scopedPictureScope == scope else { return }
        // Every input passes here, a hover and a flick's coast included: the tour's rule counts it
        // as something happening (StreamScreen.considerTour).
        lastInputAt = ProcessInfo.processInfo.systemUptime
        if byPerson {
            lastPersonInputAt = lastInputAt
            DeviceIdleTimer.shared.used()      // the person is at the device: auto-lock held off again (PR #230)
            PictureInPictureHub.shared.used(self)   // with several windows, the one used last offers it (#291)
            MicrophoneHub.shared.used(self)         // …and sends the microphone
        }
        // A click or a key from any view: what the input view remembers of what was typed goes (#138).
        if TextInputRules.movesCaret(event) { onCaretMayMove?() }
        let mayDefer = byPerson && manualInput.waitingForSource
            && connection.map({ manualSourceEligible(on: $0) }) == true
        guard manualInput.forwards(event, mayDefer: mayDefer) else {
            drainManualInput()
            return
        }
        let tagged = tagScopedRelease(event)
        queue.async { [weak self] in
            guard let self else { return }
            if let scopedInputOwner, self.connection !== scopedInputOwner { return }
            // Every input hands this device the pointer, coalesced moves included, here where the
            // Mac's reports are judged, so none can slip between an input and its count.
            self.pointerNoteSent(event)
            guard case .pointer(.move, _, _, _) = event else {
                self.flushPendingMove()
                let payload = ScopedWindowSwitch.encode(tagged ?? Wire.encode(event), scope: scope)
                if let owner = scopedInputOwner {
                    let message = StreamMessage(kind: .input, timestamp: Date().timeIntervalSince1970,
                                                isKeyframe: false, payload: payload)
                    _ = self.link.sendOnCurrent(message.serialized(), connection: owner, list: list)
                } else {
                    self.send(.input, payload)
                }
                return
            }
            self.sendLatest(.input, Wire.encode(event))
        }
    }

    /// On `queue`: a message of which only the newest matters (a pointer move, a Pencil's hover), at
    /// most one per `moveInterval`; one that comes sooner waits, replacing any that waited.
    private func sendLatest(_ kind: StreamMessageKind, _ payload: Data) {
        let now = CACurrentMediaTime()
        let due = lastMoveAt + Self.moveInterval
        if now >= due {
            pendingMove = nil
            lastMoveAt = now
            send(kind, payload)
        } else {
            pendingMove = (kind, payload)   // replaces any older pending move
            if !moveFlushScheduled {
                moveFlushScheduled = true
                queue.asyncAfter(deadline: .now() + (due - now)) { [weak self] in
                    guard let self else { return }
                    self.moveFlushScheduled = false
                    self.flushPendingMove()
                }
            }
        }
    }

    /// This device's switch for three-finger gestures (the Settings panel's This iPad group): on
    /// unless turned off. The device's own preference, never sent to the Mac; read at each gesture.
    static let gesturesKey = "Sill.trackpadGestures"
    static var gesturesOn: Bool {
        // `bool(forKey:)`, not `as? Bool`: a launch argument's "0" is a string, which it reads as
        // @AppStorage does, so the switch and the panel always agree.
        let defaults = UserDefaults.standard
        return defaults.object(forKey: gesturesKey) == nil || defaults.bool(forKey: gesturesKey)
    }

    /// This device's switch for Reverse Scrolling (the Settings panel's This iPad group; issue #143): off
    /// unless turned on. While on, a finger dragged over the picture and two fingers on the on-screen
    /// trackpad scroll the content the other way, their coast too; a connected trackpad or mouse keeps
    /// iPadOS's own Natural Scrolling (`ScrollDirection`). The device's own preference, never sent to
    /// the Mac; read as each scroll begins (`InputOverlayView`, `TrackpadSurface`).
    static let reverseScrollKey = "Sill.reverseScroll"
    static var reverseScrollOn: Bool { UserDefaults.standard.bool(forKey: reverseScrollKey) }

    /// This device's switch for Larger Picture (the Settings panel's This iPhone group; issue #58,
    /// docs/larger-picture-plan.md): off unless turned on. The device's own preference, never sent to
    /// the Mac; the stream screen reads it with what streams (`active`): it acts only while a window
    /// does (`PhonePortraitLayout.largerPicture(switchOn:streaming:)`).
    static let largerPictureKey = "Sill.largerPicture"

    /// A three- or four-finger gesture a surface decided (TrackpadGestures, StrokeObserver), to the
    /// Mac as kind 28, which turns it into its own shortcut (docs/trackpad-gestures-plan.md §6.3):
    /// only while this device's switch is on and the Mac says it takes gestures. While a window
    /// streams, the Desktop first, as its button picks it: none of the views a gesture opens
    /// (Mission Control, App Exposé, Apps, Show Desktop) is in a window's picture. A pointer move
    /// still waiting goes before the gesture, as before any input but a move. Nothing else: no
    /// pointer, no scroll, and a latched modifier stays latched. Main thread. True when it went.
    @discardableResult
    func sendGesture(_ gesture: TrackpadGestures.Gesture, fingers: Int) -> Bool {
        guard !hostScopedWindow, !appInBackground, sceneInFront, !manualInputWaiting else { return false }
        var windowStreams = false
        if case .window = active { windowStreams = true }
        let plan = TrackpadGestures.sending(switchOn: Self.gesturesOn, connected: connected, hostGestures: hostGestures,
                                            generation: TrackpadGesture.generation, windowStreams: windowStreams)
        guard plan.send else { return false }
        let payload = Wire.encode(TrackpadGesture(gesture: gesture.rawValue, fingers: fingers))
        if plan.desktopFirst {
            select(.desktop)
            return manualInput.deferGesture(payload)
        }
        onCaretMayMove?()
        queue.async { [weak self] in
            guard let self else { return }
            self.flushPendingMove()
            self.send(.gesture, payload)
        }
        return true
    }

    /// On `queue`.
    private func flushPendingMove() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        lastMoveAt = CACurrentMediaTime()
        send(move.kind, move.payload)
    }

    // MARK: - Apple Pencil (docs/pencil-pressure-plan.md §5)

    /// This device's switch for the Pencil as a pen, Pencil Pressure and Tilt (the Settings panel's This
    /// iPad group): off unless turned on (PencilSettings). The device's own preference, never sent to the
    /// Mac; read as each stroke begins.
    static let pencilKey = PencilSettings.pressureKey
    /// Its four switches as the device keeps them, each its own default when never set.
    static var pencilSettings: PencilSettings {
        let defaults = UserDefaults.standard
        return PencilSettings(stored: { defaults.object(forKey: $0) == nil ? nil : defaults.bool(forKey: $0) })
    }

    /// Whether a Pencil's next stroke goes to the Mac as a pen's (kind 45) rather than the mouse's
    /// (kind 8): the switch on, and a Mac whose window list says it takes one. Main thread.
    var pencilAsPen: Bool {
        !hostScopedWindow && PenStrokes.penMode(switchOn: Self.pencilSettings.pressure, connected: connected, hostPencil: hostPencil,
                           generation: PenInput.generation)
    }

    /// One Pencil message to the Mac (kind 45), as `sendInput` sends kind 8: it counts as input for the
    /// tour's rule and hands this device the pointer; a hover goes as pointer moves do, the newest
    /// only, and everything else at once, after a move or hover still waiting. Main thread.
    func sendPen(_ input: PenInput) {
        lastInputAt = ProcessInfo.processInfo.systemUptime
        #if DEBUG
        if inputPaused { print("tour: INPUT SENT WHILE THE TOUR SHOWED: pen \(input.phase)") }
        #endif
        let payload = Wire.encode(input)
        let place = input.samples?.last.map { CGPoint(x: $0.x, y: $0.y) }
        let latestOnly = input.phase == PenInput.hover
        queue.async { [weak self] in
            guard let self else { return }
            self.pointerNote(place.map { .pointer($0) } ?? .other, "a Pencil's \(input.phase)")
            if latestOnly {
                self.sendLatest(.pen, payload)
            } else {
                self.flushPendingMove()
                self.send(.pen, payload)
            }
        }
    }

    /// The Pencil's tip on the glass, for the fingers that say nothing meanwhile (PenStrokes.Palm):
    /// shared by the stream's overlay, which sees the Pencil, and the portrait trackpad under it,
    /// where the hand that holds it rests. Main thread.
    private var palm = PenStrokes.Palm()

    /// The Pencil's tip landed (`true`) or lifted, at `time` (a touch's clock).
    func pencilTouching(_ touching: Bool, at time: TimeInterval) { palm.pencil(touching: touching, at: time) }

    /// Whether a finger stroke that began at `began` (a touch's clock) says nothing: a resting palm, while
    /// the Pencil goes as a pen and Ignore Fingers While Drawing is on (PencilSettings.palmRule). Else a
    /// finger is a finger, as with a Pencil that is the mouse.
    func fingersSilent(strokeBeganAt began: TimeInterval) -> Bool {
        Self.pencilSettings.palmRule(penMode: pencilAsPen) && palm.silent(strokeBeganAt: began)
    }

    /// What the stream's surfaces need of this client for a Pencil.
    var penLink: PenLink {
        PenLink(asPen: { [weak self] in self?.pencilAsPen ?? false },
                send: { [weak self] in self?.sendPen($0) },
                touching: { [weak self] in self?.pencilTouching($0, at: $1) },
                fingersSilent: { [weak self] in self?.fingersSilent(strokeBeganAt: $0) ?? false },
                settings: { Self.pencilSettings },
                takesPointerTilt: { [weak self] in (self?.hostPointerTilt ?? 0) >= PointerTilt.generation })
    }

    private func send(_ kind: StreamMessageKind, _ payload: Data) {
        let message = StreamMessage(kind: kind, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: payload)
        link.send(message.serialized())
    }

    /// A pick, a launch, a window's button or a menu item, behind the input already on its way
    /// (`sendInput` hops to `queue`, which is serial): what an input method was still composing, sent
    /// just before as `onCaretMayMove` let go of it, and anything typed a moment earlier reach the Mac
    /// before it moves the caret, where the caret was. Sent straight away, it could overtake them.
    private func sendAfterInput(_ kind: StreamMessageKind, _ payload: Data) {
        queue.async { [weak self] in self?.send(kind, payload) }
    }

    // MARK: - The pointer (docs/pointer-visibility-plan.md §7.3)
    //
    // Who moved the Mac's pointer last decides what the one sprite shows: the Mac (its own mouse, an
    // app warping it) or another device, and the sprite is the Mac's pointer where kind 26 says it is,
    // over the stream; this device, and the sprite is its own only for the portrait trackpad (the
    // Pencil's with Q2's flip), else nothing. This device's input makes it the one (on `queue`, in
    // sendInput's block); a fresh report from the Mac (kind 26, on `queue` too) makes it the Mac's.
    // `renderPointer` puts the result on screen.

    /// Hands the sprite what it shows now: the feed as it stands, this device's own pointer, the
    /// layout, `active` and the pad's fingers (PointerPresence.sprite). Runs when any of them changes,
    /// and at Q1's timer. Main thread.
    func renderPointer() {
        presence.follow(pointerFeed.current)
        let now = ProcessInfo.processInfo.systemUptime
        onPointerChange?(presence.sprite(now: now))
        // Q1's flip: one re-render when the trackpad's pointer is due to go. Never while the linger
        // is off (its end is then nil), and never again once that time has passed.
        lingerRender?.cancel()
        lingerRender = nil
        if let ends = presence.lingerEnds, ends >= now {
            let work = DispatchWorkItem { [weak self] in self?.renderPointer() }
            lingerRender = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (ends - now) + 0.01, execute: work)
        }
    }

    /// This device's own pointer and what drew it (§7.5): the trackpad's cursor, the Pencil's
    /// position, or nil for a finger on the stream, typing, a key or the iPad's own pointer (iPadOS
    /// draws that one). Called alongside the input that goes out anyway, never instead of it. A flip
    /// between none and some still tells the host (`setLocalCursor`), as it did; the Mac's arrow
    /// never does. Main thread.
    func setOwnPointer(_ p: CGPoint?, from origin: PointerPresence.Origin) {
        let flipped = (p == nil) != (presence.own == nil)
        presence.setOwn(p, from: origin)
        if flipped { setLocalCursor(p != nil) }
        renderPointer()
    }

    /// The feed, from one look, for the pad (§7.3): its anchor, where a trackpad stroke carries on from
    /// (the newer of the Mac's last position over the stream and this device's last pointer event),
    /// and its re-seeds, how many times the Mac or another device took the pointer from this device
    /// or moved it on, which the pad compares with its own count to re-seed from the anchor
    /// mid-stroke (PadCursor.catchUp). Any thread.
    var pointerFeedState: PointerFeedState { pointerFeed.current }

    /// The laptop layout (inner or outer portrait), where the trackpad's pointer shows. Main thread.
    func setPointerLayout(portrait: Bool) {
        guard presence.portrait != portrait else { return }
        presence.portrait = portrait
        renderPointer()   // a rotation: the trackpad's arrow goes in landscape and comes back in portrait
    }

    /// How many fingers are on the portrait pad; only Q1's flip reads it. Main thread.
    func trackpadFingers(_ n: Int) {
        presence.fingers(n, now: ProcessInfo.processInfo.systemUptime)
        renderPointer()
    }

    /// A key from the portrait key row: it hands this device the pointer, as every input does, and
    /// keeps what the sprite shows (PointerPresence.ownForKeyRow): the Mac's arrow stays where it is,
    /// as this device's own, instead of the pad's cursor from before the Mac took over. Main thread.
    func sendFromKeyRow(_ event: InputEvent) {
        presence.follow(pointerFeed.current)
        if let kept = presence.ownForKeyRow() { setOwnPointer(kept.own, from: kept.origin) }
        sendInput(event)
    }

    /// The frame's size changed (another source, an Aa resize): this device's own pointer, while it
    /// shows under this device's control, starts again in the middle and the Mac's goes there too, as
    /// before; the Mac's arrow waits for the host's next report, which is in the new geometry already
    /// (PointerPresence.recentresOnNewFrame). The display view calls it. Main thread.
    func pointerFrameChanged() {
        presence.follow(pointerFeed.current)
        guard presence.recentresOnNewFrame(now: ProcessInfo.processInfo.systemUptime) else { return }
        setOwnPointer(CGPoint(x: 0.5, y: 0.5), from: presence.origin)
        // While the tour shows nothing goes to the Mac as input, nor while Picture in Picture shows the
        // picture outside Sill's window (#291): its cursor follows at the end.
        if deviceInputHeld { pointerMoveOwed = true; return }
        sendInput(.pointer(.move, x: 0.5, y: 0.5), byPerson: false)
    }

    /// A new session, or none (a new dial, a remote dial's winner, tearDown): the Mac has the pointer
    /// until this device's first input (Q6), nowhere yet. Reset on main, so the sprite goes at once,
    /// and again on `queue`, behind anything of the old connection still being handled there, so no
    /// late report of it outlives the reset. Main thread.
    private func resetPointerFeed() {
        pointerFeed.reset()
        queue.async {
            self.pointerFeed.reset()
            #if DEBUG
            self.pointerStaleLoggedAt = -.infinity
            self.pointerRestatementLoggedAt = -.infinity
            self.pointerHeard = false
            #endif
            DispatchQueue.main.async { self.renderPointer() }
        }
        renderPointer()
    }

    /// The session is over (tearDown): the feed, this device's own pointer and the pad's fingers.
    private func resetPointer() {
        resetPointerFeed()
        presence.fingers(0, now: ProcessInfo.processInfo.systemUptime)
        setOwnPointer(nil, from: .none)
    }

    /// On `queue`, in sendInput's block: one input this device sends, coalesced moves included. It
    /// makes this device the one moving the pointer, a pointer event's position the anchor, and a
    /// position among those it sent lately (a hand-over's carry-over reads them); main is told only
    /// when the pointer came here with it.
    private func pointerNoteSent(_ event: InputEvent) {
        switch event {
        case .pointer(let action, let x, let y, _): pointerNote(.pointer(CGPoint(x: x, y: y)), "a pointer \(action)")
        case .scroll(let x, let y, _, _): pointerNote(.scroll(CGPoint(x: x, y: y)), "a scroll")
        case .scrollGesture(let phase, let x, let y): pointerNote(.scroll(CGPoint(x: x, y: y)), "a scroll's \(phase)")
        case .text: pointerNote(.other, "text")
        case .key(let usage, let down, _): pointerNote(.other, "key \(usage) \(down ? "down" : "up")")
        case .terminalShortcut: pointerNote(.other, "a terminal shortcut")
        case .magnify(let phase, let x, let y, _): pointerNote(.scroll(CGPoint(x: x, y: y)), "a pinch's \(phase)")
        case .rotate(let phase, let x, let y, _): pointerNote(.scroll(CGPoint(x: x, y: y)), "a turn's \(phase)")
        }
    }

    /// The same for what was sent, whichever kind carried it (a Pencil's message is a pointer event at
    /// its last sample; its leave has no place). `what` names it for a debug build's console only.
    private func pointerNote(_ sent: PointerFeedState.Sent, _ what: @autoclosure () -> String) {
        guard pointerFeed.sent(sent, now: CACurrentMediaTime()) else { return }
        #if DEBUG
        // What took it, so a console says which input went (full screen's swipe in sends none).
        print("pointer: this device has it (\(what()))")
        #endif
        DispatchQueue.main.async { self.renderPointer() }
    }

    /// On `queue`: kind 26, where the Mac's pointer is while this device is not the one moving it.
    /// Judged here, where this device's input is sent and counted: stale when the Mac built it before
    /// reading this device's latest input (its `seen` below what SessionLink counted on this
    /// connection, or a coalesced move still waiting to go out); during a hand-over's carry-over, this
    /// device's own position reported back; else news, the pointer the Mac's (§3.3, §7.3).
    private func receivePointer(_ data: Data) {
        guard let report = Wire.decode(MacPointer.self, from: data) else { return }
        let sentOnSession = link.inputsOnSession
        let movePending = pendingMove != nil
        let position = report.position.map { CGPoint(x: $0.x, y: $0.y) }
        let now = CACurrentMediaTime()
        switch pointerFeed.report(at: position, seen: report.seen, sentOnSession: sentOnSession, movePending: movePending, now: now) {
        case .stale:
            #if DEBUG
            if now - pointerStaleLoggedAt >= 1 {
                pointerStaleLoggedAt = now
                print("pointer: ignored a position the Mac sent before reading this device's input (seen \(report.seen ?? 0), sent \(sentOnSession)\(movePending ? ", a move waiting" : ""))")
            }
            #endif
        case .restatement:
            #if DEBUG
            if now - pointerRestatementLoggedAt >= 1 {
                pointerRestatementLoggedAt = now
                print("pointer: ignored the Mac restating this device's own position on the new connection")
            }
            #endif
        case .news(let tookOver, let changed):
            #if DEBUG
            // Once per hand-over, and the session's first report: not per position.
            if tookOver || !pointerHeard {
                print(position.map { String(format: "pointer: the Mac has it at %.4f,%.4f", Double($0.x), Double($0.y)) }
                      ?? "pointer: the Mac has it, off the stream")
            }
            pointerHeard = true
            #endif
            guard changed else { return }
            // Rendered whatever connection carries the session by then: the render only reads the
            // feed, which holds this report already, so it is never wrong. A report that lands just
            // before a move hands the session to a new connection (`finishMove`) was otherwise never
            // drawn: the new connection's first report says the same, which changes nothing, so
            // nothing rendered it until the Mac's pointer moved again (the review, 2026-09-27).
            DispatchQueue.main.async { self.renderPointer() }
        }
    }

    #if DEBUG
    /// The layout harness (`-SillPointer`, ContentView): the mock's pointer in one of the plan's
    /// states, as the feed and this device's input would leave it: `mac@X,Y` (the Mac has it, over
    /// the stream), `hidden` (the Mac has it, off the stream), `device@X,Y` (this device's trackpad),
    /// `pencil@X,Y` (its Pencil) or `pen@X,Y` (its Pencil hovering as a pen); `pencilShows` is Q2's
    /// flip (`-SillPencilPointer 1`). False for
    /// a state it does not know. Main thread.
    func debugSeedPointer(_ state: String, pencilShows: Bool) -> Bool {
        let parts = state.lowercased().split(separator: "@", maxSplits: 1).map(String.init)
        var at: CGPoint?
        if parts.count == 2 {
            let xy = parts[1].split(separator: ",").compactMap { Double($0) }
            guard xy.count == 2 else { return false }
            at = CGPoint(x: xy[0], y: xy[1])
        }
        presence.pencilShowsPointer = pencilShows
        switch (parts[0], at) {
        case ("mac", let p?):
            _ = pointerFeed.report(at: p, seen: 0, sentOnSession: 0, movePending: false, now: CACurrentMediaTime())
        case ("hidden", nil):
            _ = pointerFeed.report(at: nil, seen: 0, sentOnSession: 0, movePending: false, now: CACurrentMediaTime())
        case ("device", let p?):
            _ = pointerFeed.sent(.pointer(p), now: CACurrentMediaTime())
            presence.setOwn(p, from: .trackpad)
        case ("pencil", let p?):
            _ = pointerFeed.sent(.pointer(p), now: CACurrentMediaTime())
            presence.setOwn(p, from: .pencil)
        case ("pen", let p?):
            _ = pointerFeed.sent(.pointer(p), now: CACurrentMediaTime())
            presence.setOwn(p, from: .penHover)
            presence.cursorIsAppOwn = true   // over an app's own cursor (a brush outline), where it shows
        default:
            return false
        }
        renderPointer()
        return true
    }
    #endif

    // MARK: - Host → client

    /// Reads `c` (MessageReader) for as long as SessionLink reads it: a replaced connection's
    /// reading stops at its next read instead of reading from the new one, and the direct connection
    /// a move is leaving is read on until its fence's pong (`deliver`), by the same reader, so no
    /// message is split between two. Every header and every piece of a payload stamps liveness
    /// (`lastReceivedAt`), so a large message crossing a slow path keeps its session alive. On
    /// `queue`.
    private weak var creditConnection: NWConnection?
    private var viewerCredit: ViewerCreditReader?

    private func sendViewerCredit(on connection: NWConnection, now: Double, force: Bool = false) {
        guard let payload = viewerCredit?.acknowledgement(now: now, force: force) else { return }
        let message = StreamMessage(kind: .viewerCredit, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: payload)
        link.sendControl(message.serialized(), on: connection)
    }

    private func startReading(_ c: NWConnection, paired: Bool) {
        MessageReader(connection: c,
                      stillReads: { [weak self] in self?.link.reads(c) ?? false },
                      onBytes: { [weak self] count in
                          guard let self else { return }
                          let now = CACurrentMediaTime()
                          self.lastReceivedAt = now
                          if c === self.connection, c === self.creditConnection {
                              self.viewerCredit?.receivedBytes(count, now: now)
                              self.sendViewerCredit(on: c, now: now)
                          }
                      },
                      onMessage: { [weak self] packet in self?.deliver(packet, from: c, paired: paired) },
                      onEnd: { [weak self] end in self?.readingEnded(c, end) }).start()
    }

    /// `c`'s reading ended by itself. On `queue`.
    private func readingEnded(_ c: NWConnection, _ end: MessageReader.End) {
        switch end {
        case .closed(let error):
            // EOF (the host closed cleanly) or a read error, between messages or in the middle of
            // one: both mean the Mac is gone.
            if let error { print("read error: \(error)") }
            connectionLost(c, error: error)
        case .tooBig(let header):
            // Nothing a Sill host sends is bigger (docs/remote-access-plan.md §3.7): closed, and on
            // a remote dial that is "not Sill".
            print("closing: the host announced a \(header.payloadLength)-byte message (kind \(header.kind.rawValue))")
            connectionLost(c, end: .notSill)
            c.cancel()
        }
    }

    /// On the network queue. A message from the session's connection is handled. One from the
    /// direct connection a move is leaving only matters if it is the fence's pong, which says the
    /// Mac has read everything sent there; the network connection brings all the rest.
    private func deliver(_ packet: ReceivedHostPacket, from c: NWConnection, paired: Bool, replaying: Bool = false) {
        let header = packet.header
        let data = packet.payload
        if c === connection {
            if creditConnection !== c {
                creditConnection = c
                viewerCredit = nil
            }
            let now = CACurrentMediaTime()
            if header.kind == .viewerCredit, paired, data.isEmpty, viewerCredit == nil, header.timestamp.isFinite {
                viewerCredit = ViewerCreditReader(hostTime: header.timestamp, now: now)
                sendViewerCredit(on: c, now: now, force: true)
                return
            }
            if viewerCredit != nil {
                if replaying { viewerCredit?.receivedBufferedMessage(payloadBytes: data.count) }
                if header.kind == .pong, data.count == 8 {
                    viewerCredit?.observePong(hostTime: header.timestamp, now: now,
                                              pingSentAt: Double(bitPattern: data.readBigEndianUInt64()))
                }
                let keyframe = header.kind == .frame && header.isKeyframe
                sendViewerCredit(on: c, now: now, force: keyframe)
                if header.kind == .frame, viewerCredit?.allowsFrame(header, now: now) == false { return }
            }
            handle(header, data, from: c, paired: paired, listReceipt: packet.windowList)
        } else if header.kind == .pong, let released = link.fenceReturned(data, on: c) {
            fenceEnded(c, released, why: "the Mac has read all the direct connection carried")
        }
    }

    /// On the network queue. Control frames from the host have only these three directions.
    private func deliverFileMessage(_ data: Data, on owner: NWConnection) {
        if let op = data.first, op >= UploadWire.Op.offer.rawValue {
            guard let frame = UploadWire.Frame.parse(data, fromDevice: false),
                  fileDeliverySlots.wait(timeout: .now()) == .success else { return }
            let slots = fileDeliverySlots
            DispatchQueue.main.async { [weak self] in
                defer { slots.signal() }
                self?.fileSender.receive(frame, on: owner)
            }
            return
        }
        guard let message = FileTransfer.Message.parse(data) else { return }
        let id: String
        switch message {
        case .offer(let offer): id = offer.id
        case .chunk(let chunk): id = chunk.id
        case .cancel(let cancel): id = cancel.id
        case .appleUpdateInfo(let info): id = info.id
        case .accept, .ack, .complete, .updateCheck, .updateInfo, .updateDownload, .appleUpdateCheck, .appleUpdateInstall: return
        }

        let slots = fileDeliverySlots
        guard slots.wait(timeout: .now()) == .success else {
            // Stop only the affected transfer. Keep video and input on the same connection.
            let overflow = fileOverflowSlot
            guard overflow.wait(timeout: .now()) == .success else { return }
            DispatchQueue.main.async { [weak self] in
                defer { overflow.signal() }
                self?.fileReceiver.overloaded(id: id, on: owner)
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.canReceiveFile(on: owner) else { slots.signal(); return }
            if case .appleUpdateInfo(let info) = message {
                self.receiveAppleUpdate(info, on: owner)
                slots.signal()
            } else {
                self.fileReceiver.receive(message, on: owner) { slots.signal() }
            }
        }
    }

    /// On the network queue.
    private func handle(_ header: StreamHeader, _ data: Data, from receivedOn: NWConnection, paired pairedConnection: Bool,
                        listReceipt: ViewerWindowListReceipt?) {
        if pipReader !== receivedOn {
            pipReader = receivedOn
            pipProducer = nil
            pipCatalog = (.none, nil)
            onPiPSource?(nil, false)
        }
        switch header.kind {
        case .pipPictureOwner:
            pipProducer = pairedConnection && data.count <= 256 && !data.isEmpty
                ? Wire.decode(PiPPictureOwner.self, from: data) : nil
            applyPiPOwner()
        case .fileTransfer:
            if pairedConnection { deliverFileMessage(data, on: receivedOn) }
        case .terminalSession:
            guard pairedConnection, let frame = MacTerminal.Frame.decode(data, from: .host),
                  macTerminalOfferLock.withLock({
                      macTerminalOfferOwner == ObjectIdentifier(receivedOn) && macTerminalWireID == frame.id
                  }) else { return }
            guard macTerminalDeliverySlots.wait(timeout: .now()) == .success else {
                // A missing chunk can corrupt terminal state. End the matching panel and keep video playing.
                guard macTerminalOverflowSlot.wait(timeout: .now()) == .success else { return }
                DispatchQueue.main.async {
                    defer { self.macTerminalOverflowSlot.signal() }
                    if self.macTerminal?.id == frame.id, self.macTerminal?.owner === receivedOn {
                        self.closeMacTerminal(notice: "Terminal output arrived too quickly.")
                    }
                }
                return
            }
            DispatchQueue.main.async {
                defer { self.macTerminalDeliverySlots.signal() }
                self.receiveMacTerminal(frame, on: receivedOn)
            }
        case .screenSignIn:
            guard macSignInDeliverySlots.wait(timeout: .now()) == .success else {
                // An authenticated peer exceeded the number of in-flight frames this channel permits.
                receivedOn.cancel()
                return
            }
            let frame = data.count <= ScreenSignIn.maxPayloadBytes ? ScreenSignIn.Frame.decode(data) : nil
            DispatchQueue.main.async {
                defer { self.macSignInDeliverySlots.signal() }
                self.receiveMacSignIn(frame, from: receivedOn)
            }
        case .approval:
            guard pairedConnection else { return }
            let frame = data
            DispatchQueue.main.async { [weak self] in
                self?.receiveApproval(frame)
            }
        case .parameterSets:
            guard scopedFrameAdmission != false else { return }
            if let ps = ParameterSets(encoded: data) {
                lastParameterSets = ps
                if data != lastParameterSetsData { framesSinceKeyframe += 1 }   // a new picture: the kept keyframe is not it
                lastParameterSetsData = data
                recordingTap?.parameterSets(data, arrival: CACurrentMediaTime())
                let sameGrant = pairedConnection && scopedFrameAdmission == true && listedPictureScope != nil
                    && incomingPictureScope == nil && !lockListed && !offConsoleListed
                onParameterSets?(ps, sameGrant)
            }
        case .frame:
            guard scopedFrameAdmission != false else { return }
            // Every frame is a sample, stamped on arrival before the hand-off to the display layer:
            // the worst frame of a second is the stutter, and one sample in fifteen missed it.
            // Clocks that disagree can make an age negative; nothing arrives before it was sent, so
            // that reads as 0, which keeps -1 free on the wire for "no frame this second".
            let age = (Date().timeIntervalSince1970 - header.timestamp) * 1000
            if age.isFinite { frameAgeSamples.append(min(max(age, 0), Self.sampleCeilingMs)) }
            frameCounter += 1
            let arrival = CACurrentMediaTime()
            framesSinceKeyframe = header.isKeyframe ? 0 : framesSinceKeyframe + 1
            if header.isKeyframe, let ps = lastParameterSets {
                lastKeyframe = (data, ps, header.timestamp, arrival)   // the tile's picture (ConnectionList); its payload, not a copy
                if let token = keyframeWanted {
                    keyframeWanted = nil
                    DispatchQueue.main.async { self.freshKeyframeCame(token, timedOut: false) }
                }
            }
            // The first keyframe after a locked Mac's unlock: its picture is back, the cover goes.
            if header.isKeyframe, unlockWaitsForKeyframe {
                unlockWaitsForKeyframe = false
                DispatchQueue.main.async { self.lockShadeChanged(LockedMac.shade(self.lockShade, frameIsKeyframe: true)) }
            }
            frameForSound(header)
            // The recording takes every frame as it came, before the display's own waits (Picture in Picture's
            // pause, a flushed layer, a locked Mac's blank): docs/recording-plan.md, rule 5.
            recordingTap?.frame(data, stamp: header.timestamp, isKeyframe: header.isKeyframe, arrival: arrival)
            let hasCurrentFormat = incomingPictureScope == nil || lastParameterSets != nil
            let enqueued = hasCurrentFormat && onFrame?(data, header.isKeyframe) == true
            if enqueued, header.isKeyframe, lastParameterSets != nil, let scope = incomingPictureScope {
                incomingPictureScope = nil
                DispatchQueue.main.async {
                    guard self.connection === receivedOn,
                          self.scopedWindowSwitch == scope || (self.active == .desktop
                              && self.viewerModeState?.mirrorPictureScope == scope) else { return }
                    self.scopedPictureScope = scope
                    if self.viewerModeState?.mirrorPictureScope == scope { self.reconcileMirrorControl() }
                }
            }
            if enqueued, header.isKeyframe, lastParameterSets != nil, let picture = incomingMirrorInputPicture {
                incomingMirrorInputPicture = nil
                DispatchQueue.main.async {
                    guard self.connection === receivedOn,
                          self.viewerModeState?.mirrorInputPicture == picture else { return }
                    self.presentedMirrorInputPicture = picture
                }
            }
            if header.isKeyframe, lastParameterSets != nil, scopedFrameAdmission == true,
               let windowID = pendingRememberWindowID {
                pendingRememberWindowID = nil
                DispatchQueue.main.async {
                    guard self.connection === receivedOn else { return }
                    self.rememberSharedApp(windowID: windowID, paired: pairedConnection)
                }
            }
        case .windowList:
            guard let listReceipt, let list = Wire.decode(WindowList.self, from: data) else { return }
            let from = receivedOn
            link.noteWindowList(listReceipt, on: from)
            let switchScope = ScopedWindowSwitch.pictureScope(in: list, paired: pairedConnection)
            let mirrorScope = ViewerModeState.mirrorPictureScope(in: list, paired: pairedConnection)
            let pictureScope = switchScope ?? mirrorScope
            let inputPicture = mirrorScope == nil ? nil : list.viewerModes?.mirrorInputPicture
            let inputPictureChanged = inputPicture != listedMirrorInputPicture
            if inputPictureChanged {
                listedMirrorInputPicture = inputPicture
                incomingMirrorInputPicture = inputPicture
            }
            if pictureScope != listedPictureScope {
                if listedPictureScope != nil, pictureScope != nil { onScopedPictureChange?() }
                listedPictureScope = pictureScope
                incomingPictureScope = pictureScope
                lastParameterSets = nil
                lastKeyframe = nil
                if pictureScope != nil { send(.keyframeRequest, Data()) }
            } else if inputPictureChanged && inputPicture != nil {
                // A new control grant on the same display still needs a frame of its own.
                send(.keyframeRequest, Data())
            }
            if list.scopedWindow == true, list.locked != true, case .window(let windowID) = list.active {
                pendingRememberWindowID = windowID
            } else {
                pendingRememberWindowID = nil
            }
            let signInList = MacSignInList(list)
            macSignInScopeLock.withLock {
                guard connection === from else { return }
                rawMacSignInScope = (ObjectIdentifier(from), signInList)
            }
            let scopedAudio = Self.scopedSoundGrant(in: list)
            let scopedMic = Self.scopedMicrophoneGrant(in: list)
            sound.windowList(owner: ObjectIdentifier(from), scoped: list.scopedWindow == true,
                             locked: list.locked == true, source: list.active, grant: scopedAudio)
            if list.scopedWindow == true || scopedFrameAdmission != nil {
                if mirrorScope != nil {
                    scopedFrameAdmission = true
                } else if list.scopedWindow == true, case .window = list.active {
                    scopedFrameAdmission = true
                } else {
                    scopedFrameAdmission = false
                    lastParameterSets = nil
                    lastKeyframe = nil
                    onBlank?()
                }
            }
            // A Mac switched to another user (docs/locked-mac-plan.md): its picture goes at once, here,
            // before any later frame (the Mac sends a black placeholder; an older one's last frame would stay
            // otherwise), and after the unlock the first keyframe ends the cover. This session's own screen
            // locked: the Mac streams its lock screen, so the picture stays.
            // The off-console view (docs/off-console-plan.md): the Mac shows this session anyway, so its picture
            // stays and nothing covers it (LockedMac.covers).
            let why = LockedMac.why(list)
            let uploadUpdate = readUploadGrant(list.uploadGrant,
                offered: why == nil && pairedConnection && list.hostFileReceive == UploadWire.generation, on: from)
            let fileUnlockRevision: UInt64? = fileWireLock.withLock {
                guard connection === from else { return nil }
                if why != nil {
                    fileWireOwner = nil
                    fileWireRevision &+= 1
                    return nil
                }
                guard pairedConnection, fileWireEnded != ObjectIdentifier(from) else { return nil }
                return fileWireRevision
            }
            let terminalOffered = pairedConnection && why == nil && list.macTerminal == MacTerminal.generation
            macTerminalOfferLock.withLock {
                guard connection === from else { return }
                macTerminalOfferOwner = terminalOffered ? ObjectIdentifier(from) : nil
            }
            let view = LockedMac.view(list)
            let wasOffConsole = offConsoleListed
            let covered = LockedMac.covers(why, view: view)
            pipCatalog = (pairedConnection && list.scopedWindow != true && why == nil ? list.active : .none,
                          list.desktopDisplay)
            applyPiPOwner(locking: why != nil && !lockListed)
            if covered, !wasOffConsole { onBlank?() }
            offConsoleListed = covered
            // The cover ends at the first keyframe after the Mac's picture comes back (LockedMac.shade): an
            // unlock, or this session back on the console with its screen locked, whose lock screen streams
            // (Noah's switch back of 2026-11-01: the list said locked, the lock screen's keyframe came, and
            // the cover sat its 4 s instead). Off console no frame of the Mac comes, so no keyframe ends it.
            switch why {
            case nil: if lockListed { unlockWaitsForKeyframe = true }
            case .screenLocked: if wasOffConsole { unlockWaitsForKeyframe = true }
            case .otherUser: unlockWaitsForKeyframe = false
            }
            lockListed = why != nil
            DispatchQueue.main.async {
                // Only from the current connection: a list queued by a replaced one must not
                // describe the next session.
                guard self.connection === from else { return }
                if let pairing = self.session?.dialPairing, !pairing.matches(self.savedMac(pairing.macID)) {
                    self.finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
                    return
                }
                if !self.connected, let target = self.session?.connectionLink {
                    guard target.matches(self.savedMac(target.macID)) else {
                        self.finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
                        return
                    }
                    guard RemoteConnector.matchesCheckedPath(from, endpoint: from.endpoint),
                          RemoteTLS.peerFingerprint(from) == target.pin else {
                        self.finishDisconnect(status: ConnectionLink.Failure.outsideLAN.message)
                        return
                    }
                }
                self.macSignInListChanged(signInList, from: from, why: why)
                let terminalAvailable = terminalOffered && self.pairedMacIsCurrent
                if self.macTerminalOffered != terminalAvailable { self.macTerminalOffered = terminalAvailable }
                let resumable = terminalAvailable && list.macTerminalResume == MacTerminal.resumeGeneration
                if self.macTerminalResumeOffered != resumable { self.macTerminalResumeOffered = resumable }
                self.macTerminalPersistenceOffered = resumable && list.macTerminalPersistence == MacTerminal.persistenceGeneration
                if (!terminalAvailable && (why != nil || self.macTerminal != nil || !self.sessionListed))
                    || (self.macTerminal?.persistence != nil && !self.macTerminalPersistenceOffered) {
                    self.closeMacTerminal()
                }
                let appleUpdates = pairedConnection && why == nil && self.pairedMacIsCurrent
                    && list.appleUpdate == FileTransfer.appleUpdateGeneration
                if self.appleUpdateOffered != appleUpdates { self.appleUpdateOffered = appleUpdates }
                if !appleUpdates, self.appleUpdateRequest != nil {
                    self.endAppleUpdate("The update connection ended.")
                }
                if why != nil { self.fileReceiver.interrupt(reason: FileTransfer.CancelReason.locked) }
                self.applyFileWireList(on: from, fileRevision: fileUnlockRevision, upload: uploadUpdate)
                if let selection = self.windowSelection, selection.reconnecting {
                    guard .now() < selection.deadline, let macID = selection.macID, self.session?.macID == macID,
                          let saved = self.savedMac(macID), saved.fingerprintData == selection.pin,
                          let pairing = selection.dialPairing, self.session?.dialPairing == pairing, pairing.matches(saved),
                          list.scopedWindow == true, list.launchID == selection.launchID, why == nil,
                          list.active != .desktop else {
                        self.failWindowSelection()
                        return
                    }
                    // The scoped handshake can arrive before ScreenCaptureKit finishes starting
                    // the grant. Keep the progress view until the Mac publishes the active window.
                    if list.windowPicker == nil || list.windowPicker?.state == .denied {
                        self.failWindowSelection(note: list.windowPicker?.note)
                        return
                    }
                    if list.active == .none {
                        // This authenticated list proves the socket is ready. The independent
                        // picker deadline still bounds the wait for the chosen window. Measure the
                        // new viewer under its progress cover so the host can fit the first frame.
                        self.firstListDeadline?.cancel()
                        self.firstListDeadline = nil
                        self.hostScopedWindow = true
                        self.updateScopedViewport(list, from: from, unlocked: true)
                        self.remoteSessionReady()
                        self.homeSessionReady()
                        return
                    }
                    guard case .window(let id) = list.active, list.windows.contains(where: { $0.id == id }) else {
                        self.failWindowSelection()
                        return
                    }
                    self.windowSelection = nil
                }
                if self.session?.embeddedPeerID != nil, list.scopedWindow != true || list.active == .desktop {
                    EmbeddedNetwork.shared.suppressAutomaticSelection()
                    self.finishDisconnect(status: "This Mac did not offer an approved AppShare window session.")
                    return
                }
                // A remote session, and one at home over TLS, is connected at its first window list,
                // not at `.ready`: the Mac has admitted this device's key.
                self.remoteSessionReady()
                self.homeSessionReady()
                // The host this session runs on, which a move to the network must reach again
                // (`moveProbed`); its first list is what lets a move start.
                let upload = pairedConnection && why == nil && self.pairedMacIsCurrent && list.hostFileReceive == UploadWire.generation
                if self.hostFileReceiveOffered && (!upload || self.sessionHost != list.launchID) { self.fileSender.clear() }
                if upload && !self.hostFileReceiveOffered { SharedInboxServer.shared.ensureListening() }
                self.hostFileReceiveOffered = upload
                self.sessionHost = list.launchID
                if self.hostVersion != list.hostVersion { self.hostVersion = list.hostVersion }
                if self.hostProtocol != list.protocol { self.hostProtocol = list.protocol }
                if list.scopedWindow == true, !self.hostScopedWindow { self.hostScopedWindow = true }
                self.syncWholeMacFileScene()
                let virtualDesktop = list.virtualDesktop == 1 && from === self.connection
                if virtualDesktop {
                    let first = self.virtualDesktopConnection !== from
                    self.virtualDesktopConnection = from
                    if first { self.virtualDesktopCustomSize = nil }
                    if first, let latest = self.lastViewport { self.sendViewport(latest) }
                } else if self.virtualDesktopConnection === from {
                    self.virtualDesktopConnection = nil
                    self.virtualDesktopCustomSize = nil
                }
                self.scopedScrollConnection = list.scopedWindow == true && list.scopedScroll == 1 && why == nil ? from : nil
                self.updateScopedViewport(list, from: from, unlocked: why == nil)
                let terminalInput = list.scopedWindow == true ? list.terminalInput : nil
                if self.hostTerminalInput != terminalInput { self.hostTerminalInput = terminalInput }
                if self.hostGestures != list.gestures { self.hostGestures = list.gestures }
                if self.hostPinch != list.pinch { self.hostPinch = list.pinch }
                self.hostKeyRepeat = list.keyRepeat
                if self.hostRecordings != list.recordings { self.hostRecordings = list.recordings }
                self.desktopStopsChanged(list)
                // A locked Mac's list has no windows: the drawer and the panel say why, the cover over the
                // stream too (LockedMac).
                if self.lockWhy != why { self.lockWhy = why }
                if self.lockView != view { self.lockView = view }
                self.updateWindowPicker(list, locked: why != nil)
                self.updateMacDock(list, locked: why != nil)
                if let selection = self.windowSelection {
                    if WindowPickerState.endsWaitingChoice(source: selection.source, macID: selection.macID,
                                                          launchID: selection.launchID,
                                                          currentMacID: self.session?.macID, list: list) {
                        self.windowSelection = nil
                    } else if list.windowPicker == nil || list.windowPicker?.state == .denied {
                        self.failWindowSelection(note: list.windowPicker?.note)
                    } else if why != nil || list.scopedWindow != true || list.active == .desktop {
                        self.windowSelection = nil
                    }
                }
                if list.scopedWindow == true {
                    self.lockShadeChanged(why.map { .locked($0) })
                } else {
                    self.lockShadeChanged(LockedMac.shade(self.lockShade, list: why, view: view))
                }
                self.updateMacSignInOffer(self.signInOffer(signInList.offer, from: from))
                if why != .screenLocked, self.macSignInIssue != nil { self.macSignInIssue = nil }
                #if DEBUG
                print("lock: list \(list.locked == true ? "locked" : "unlocked")\(list.offConsole == true ? ", off console" : "")\(view ? ", the off-console view" : ""); cover \(self.lockShade.map { "\($0)" } ?? "none")")
                #endif
                // The clipboard: subscribe (or stop) as the Mac's word and this device's switch say.
                self.hostClipboardChanged(list.clipboard)
                // The microphone: offer, record or stop as the Mac's word and this device's switch say.
                self.scopedMicrophoneGrantChanged(self.switchingWindow ? nil : scopedMic)
                self.hostMicrophoneChanged(self.hostScopedWindow && self.scopedMicrophoneGrant == nil ? nil : list.microphone)
                if self.hostPencil != list.pencil { self.hostPencil = list.pencil }
                if self.hostPointerTilt != list.pointerTilt { self.hostPointerTilt = list.pointerTilt }
                if !self.sessionListed {
                    self.sessionListed = true
                    #if DEBUG
                    switch (list.hostVersion, list.protocol) {
                    case (nil, nil): print("host: no version (a Mac from before 2026-09-25)")
                    case (nil, let p?): print("host: no version, protocol \(p)")
                    case (let v?, let p): print("host: AppShare \(v), protocol \(p.map(String.init) ?? "?")")
                    }
                    #endif
                    self.moveToNetworkIfListed()
                    self.followBestPath()
                    self.moveHomeIfListed()
                    // Once per connection, now that the Mac has let this device in: the Mac's menus,
                    // their top level now and again whenever it changes (a Mac from before them skips it).
                    self.subscribeToMenus()
                    #if DEBUG
                    InputScript.sessionListed(self)   // -SillInputScript: its clock starts here
                    SettingsScript.sessionListed(self)   // -SillSettingsScript: and this one's
                    if let test = UserDefaults.standard.string(forKey: "SillMoveHomeTest") { self.beginMoveHomeTest(test) }
                    #endif
                }
                if self.macName != list.macName { self.macName = list.macName; self.loadWindowOrder() }
                if self.sceneInFront, pairedConnection, list.scopedWindow == true, why == nil,
                   list.scopedWindowSwitchFailed == true {
                    self.windowPickerProblem = "Couldn’t switch to that window."
                }
                let previous = self.active
                let previousWindow: WindowInfo?
                if case .window(let id) = previous { previousWindow = self.windows.first { $0.id == id } }
                else { previousWindow = nil }
                if let pending = self.pendingScopedSwitch,
                   !ScopedWindowSwitch.isPending(target: pending.target, scope: self.scopedWindowSwitch,
                                                 nextScope: switchScope, list: list) {
                    self.pendingScopedSwitch = nil
                }
                if self.scopedWindowSwitch != switchScope {
                    if previous != list.active || (self.scopedWindowSwitch != nil && switchScope != nil) {
                        self.resetMenus()
                    }
                    self.scopedPictureScope = nil
                    self.scopedFieldFocus = nil
                    self.scopedWindowSwitch = switchScope
                }
                let siblingPreviews = pairedConnection && why == nil && switchScope != nil ? list.siblingWindowPreviews : nil
                if self.siblingWindowPreviews != siblingPreviews { self.siblingWindowPreviews = siblingPreviews }
                self.sessionCheckOffered = pairedConnection && why == nil && switchScope != nil && list.sessionCheck == SessionCheck.version
                let focusOffered = ScopedFieldFocus.offeredScope(in: list, paired: pairedConnection) != nil
                if self.scopedFieldFocusOffered != focusOffered { self.scopedFieldFocusOffered = focusOffered }
                if !focusOffered, self.scopedFieldFocus != nil { self.scopedFieldFocus = nil }
                self.windows = list.windows
                self.active = list.active
                self.applyScopedSliderList(list, paired: pairedConnection && why == nil)
                self.applyViewerMode(list.viewerModes, paired: pairedConnection && self.pairedMacIsCurrent, locked: why != nil)
                if pairedConnection, why == nil, let scope = switchScope,
                   let advertised = list.scopedFrameRate, advertised.scope == scope {
                    self.scopedFrameRateConnection = from
                    if self.scopedFrameRate != advertised { self.scopedFrameRate = advertised }
                } else {
                    self.clearScopedFrameRate()
                }
                let paired: Bool
                if let session = self.session, case .remote = session.route {
                    paired = session.macID != nil
                } else {
                    paired = Self.isPaired(self.session?.home)
                }
                var divider: ScopedDivider?
                if previous != list.active { self.updateScopedDivider(nil, from: from) }
                if paired, list.scopedWindow == true, case .window = list.active, why == nil,
                   !self.switchingWindow, let advertised = list.scopedDivider,
                   advertised.isValid {
                    divider = advertised
                }
                self.updateScopedDivider(divider, from: from)
                if list.scopedWindow == true, case .window = list.active, why == nil {
                    self.updateInlineField(list.inlineField, source: list.active, connection: from, paired: paired)
                } else {
                    self.updateInlineField(nil, source: list.active, connection: from)
                }
                var field: ScopedFieldTarget?
                if list.scopedWindow == true, case .window = list.active, why == nil,
                   let token = list.scopedField, ScopedFieldEdit.isValidToken(token), let startedAt = self.connectedAt {
                    field = ScopedFieldTarget(token: token, source: list.active, startedAt: startedAt, connection: from)
                }
                if field != self.inlineSupersededField || self.inlineFieldTarget != nil {
                    self.inlineSupersededField = self.inlineFieldTarget == nil ? nil : field
                }
                if self.grantedScopedField != field { self.grantedScopedField = field }
                if let attempt = self.scopedFieldInsertion, attempt.outcome == nil, self.scopedFieldTarget != attempt.target {
                    self.finishScopedFieldInsertion(target: attempt.target, outcome: .unknown)
                }
                if self.hostScopedWindow, list.active == .none {
                    self.thumbnails.removeAll()
                    self.icons.removeAll()
                    if self.videoSize != .zero { self.videoSize = .zero }
                }
                if self.hostScopedWindow {
                    if previous != list.active || why != nil { self.revokeScopedVoice() }
                }
                self.scopedAudioGrantChanged(self.switchingWindow ? nil : scopedAudio)
                // Forget thumbnails for windows that are gone.
                let live = Set(list.windows.map(\.id))
                self.thumbnails = self.thumbnails.filter { live.contains($0.key) }
                let previews = self.scopedThumbnails.filter {
                    live.contains($0.key) && why == nil && (siblingPreviews != false || list.active == .window($0.key))
                }
                if self.scopedThumbnails.count != previews.count { self.scopedThumbnails = previews }
                self.sourceListOwner = from
                self.sourceListReceipt = listReceipt
                self.sourceListRevision &+= 1
                if let confirmed = self.confirmedManualWindow, list.active != .none,
                   list.active != .window(confirmed.id)
                    || !list.windows.contains(where: { Self.manualIdentity($0) == Self.manualIdentity(confirmed) }) {
                    self.confirmedManualWindow = nil
                }
                if !self.hostScopedWindow, why == nil, self.goodbye == nil,
                   let late = self.lastUnconfirmedManualSource, self.manualSourceCanContinue(late, on: from),
                   let catalog = self.manualSourceCatalog(on: from), late.intent.hasAcceptedResult(catalog) {
                    self.confirmManualSource()
                }
                self.updateClosedWindowDesktop(on: from, previous: previous, previousWindow: previousWindow)
                if self.resumeDeferredSource() { return }
                // The device starts on the Desktop, never on an empty panel (DiscoveryPolicy.autoDesktop):
                // on the first list of a connection, again when the Mac stopped the Desktop it streamed
                // (its capture stopped: issue #69), and when the window being watched has closed. Not
                // when a pick failed (the host still lists the window): that is the user's to retry. At
                // most once every 10 s, so a host that cannot start the Desktop does not loop; and once
                // more when those 10 s end if its own request brought nothing that lasted (`askIn`: on
                // 2026-10-28 the Mac could not start it, and the panel stayed black).
                if list.active == .none, !Self.noAutoDesktop, !self.hostScopedWindow, self.pendingManualSource == nil {
                    let watched: DiscoveryPolicy.Watched
                    if let recovery = self.closedWindowDesktop {
                        watched = .window(listed: self.closedWindowIsListed(recovery))
                    } else {
                        watched = previous == .desktop ? .desktop : .nothing
                    }
                    let sinceLastAuto = self.sinceLastAutoDesktop
                    switch DiscoveryPolicy.autoDesktop(watched: watched, sinceLastAuto: sinceLastAuto,
                                                       choseSinceLastAuto: self.choicesSent != self.choicesAtLastAuto) {
                    case .ask:
                        #if DEBUG
                        if watched == .desktop { print("session: the Mac stopped the Desktop; asking for it again") }
                        #endif
                        self.askForDesktopByItself()
                    case .askIn(let wait):
                        self.recheckDesktop(in: wait)
                    case .askAfterWait:
                        self.recheckClosedWindowDesktop(sinceLastAuto: sinceLastAuto)
                    case .leave:
                        break
                    }
                }
            }
        case .pickerPreview:
            guard pairedConnection, let preview = PickerPreview.decode(data) else { return }
            DispatchQueue.main.async {
                guard self.connection === receivedOn, self.pickerOpen, !self.pickerWantsInstalledApps,
                      self.sceneInFront, !self.appInBackground, self.goodbye == nil, self.lockWhy == nil,
                      self.viewerModePicked == nil
                          || (self.viewerModePicked == .mirror && self.viewerModeState?.active == .mirror)
                          || (self.viewerModePicked == .windows && self.viewerModeState?.active == .windows),
                      self.pickerPreviewRequested, self.pickerPreviewOffer == preview.offer,
                      self.pickerPreviewChoices?.contains(preview.choice) != false,
                      self.pickerPreviews[preview.choice] == nil,
                      self.pickerPreviews.count < WindowPickerState.maxChoices * WindowPickerState.maxPages,
                      let source = CGImageSourceCreateWithData(preview.jpeg as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceThumbnailMaxPixelSize: 160
                      ] as CFDictionary) else { return }
                self.pickerPreviews[preview.choice] = UIImage(cgImage: image)
            }
        case .macDock:
            guard pairedConnection, let message = MacDockMessage.parse(data) else { return }
            DispatchQueue.main.async {
                guard self.connection === receivedOn, self.hostScopedWindow, self.goodbye == nil, self.lockWhy == nil else { return }
                self.receivedMacDock(message)
            }
        case .sessionThumbnail:
            guard pairedConnection, let preview = ImageBlob.decodeSessionThumbnail(data),
                  let image = UIImage(data: preview.jpeg) else { return }
            DispatchQueue.main.async {
                guard self.connection === receivedOn, self.hostScopedWindow, self.sceneInFront,
                      !self.appInBackground, self.goodbye == nil, self.lockWhy == nil,
                      self.scopedWindowSwitch == preview.scope,
                      self.siblingWindowPreviews != false || self.active == .window(preview.windowID),
                      self.windows.contains(where: { $0.id == preview.windowID }) else { return }
                self.scopedThumbnails[preview.windowID] = image
            }
        case .thumbnail:
            guard let (windowID, jpeg) = ImageBlob.decodeThumbnail(data),
                  let image = UIImage(data: jpeg) else { return }
            DispatchQueue.main.async { self.thumbnails[windowID] = image }
        case .appIcon:
            guard let (bundleID, png) = ImageBlob.decodeIcon(data),
                  let image = UIImage(data: png) else { return }
            DispatchQueue.main.async { self.icons[bundleID] = image }
        case .appList:
            guard let apps = Wire.decode([AppInfo].self, from: data) else { return }
            DispatchQueue.main.async { self.apps = apps }
        case .cursorKind:
            // Kept until the kind 14 it comes before, so the shape and whether it is a standard cursor
            // change together (PointerPresence.cursorIsAppOwn).
            pendingCursorKind = Wire.decode(CursorKind.self, from: data)
        case .cursorShape:
            let kind = pendingCursorKind
            pendingCursorKind = nil
            guard let (hotspot, size, png) = CursorShapeBlob.decode(data), let image = UIImage(data: png) else { return }
            DispatchQueue.main.async {
                self.cursorShape = CursorShape(image: image, hotspot: hotspot, size: size)
                // None before it (a Mac from before kind 50): a standard cursor, as far as the Pencil goes.
                let appOwn = kind?.standard == false
                if self.presence.cursorIsAppOwn != appOwn { self.presence.cursorIsAppOwn = appOwn; self.renderPointer() }
            }
        case .macPointer:
            receivePointer(data)
        case .audio:
            // The Mac's sound: a format, or packets (StreamClient+Audio, AudioOutput).
            receiveAudio(header, data, from: receivedOn)
        case .hostSettings:
            guard let state = Wire.decode(HostSettingsState.self, from: data) else { return }
            let from = connection
            DispatchQueue.main.async {
                // A state from a connection that has since been replaced must not outlive its reset.
                guard self.connection === from else { return }
                self.receiveSettings(state)
            }
        case .pong:
            // A Paste's receipt (StreamClient+Clipboard): its own random payload, not a time.
            if data.count == ClipboardPolicy.receiptLength {
                DispatchQueue.main.async { self.clipboardReceiptCame(data) }
                return
            }
            // The host echoes the ping's payload unchanged: our own monotonic send time.
            guard data.count >= 8 else { return }
            let sent = Double(bitPattern: data.readBigEndianUInt64())
            let rtt = (CACurrentMediaTime() - sent) * 1000
            if rtt.isFinite, rtt >= 0 { rttSamples.append(min(rtt, Self.sampleCeilingMs)) }
            // For DiscoveryPolicy.pongSilence: over a cable the browser no longer lists, no pong means
            // no path.
            let at = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { self.heardPong(at) }
        case .macInfo:
            // Who this Mac is and how to reach it from afar (StreamClient+Remote), with the key the
            // connection it came on showed in its handshake (nil on a plain one): only a kind 18
            // that key signed speaks for this session's Mac (DiscoveryPolicy.macInfoNamesSession).
            guard let signed = Wire.decode(SignedMacInfo.self, from: data) else { return }
            let from = connection
            let key = from.flatMap { RemoteTLS.peerFingerprint($0) }
            DispatchQueue.main.async {
                guard self.connection === from else { return }
                self.receiveMacInfo(signed, endpoint: from?.endpoint, connectionKey: key)
            }
        case .sessionCheck:
            guard pairedConnection, let status = SessionCheck.decode(data) else { return }
            DispatchQueue.main.async {
                guard self.connection === receivedOn, self.canCheckSessionSound,
                      status.scope == self.scopedWindowSwitch else { return }
                if let notice = status.code.inputNotice, self.scopedPictureScope == status.scope {
                    self.sessionInputNotice = notice
                    self.inputNoticeRevision &+= 1
                    let revision = self.inputNoticeRevision
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                        guard let self, self.inputNoticeRevision == revision else { return }
                        self.sessionInputNotice = nil
                    }
                } else if let request = status.request, self.soundCheckRequest == request, self.soundCheckMicrophone == nil,
                          let result = status.code.micResult {
                    self.soundCheckMicrophone = result
                }
            }
        case .scopedSlider:
            guard pairedConnection, let message = ScopedSlider.decode(data) else { return }
            DispatchQueue.main.async {
                guard self.connection === receivedOn else { return }
                self.receiveScopedSlider(message)
            }
        case .unlockDialog:
            guard pairedConnection, let message = UnlockDialog.decode(data) else { return }
            DispatchQueue.main.async {
                guard self.connection === receivedOn else { return }
                self.receiveUnlockDialog(message)
            }
        case .scopedFieldFocus:
            guard pairedConnection, let hint = ScopedFieldFocus.decode(data) else { return }
            DispatchQueue.main.async {
                guard self.connection === receivedOn else { return }
                if self.viewerModePicked == .mirror {
                    guard hint.follows(self.mirrorFieldFocus, scope: self.mirrorInputScope) else { return }
                    self.mirrorFieldFocus = hint
                    return
                }
                guard self.scopedFieldFocusOffered, self.lockWhy == nil,
                      hint.follows(self.scopedFieldFocus, scope: self.scopedWindowSwitch) else { return }
                self.scopedFieldFocus = hint
            }
        case .inlineFieldEdit:
            guard data.count <= 1024, let reply = Wire.decode(InlineFieldEditReply.self, from: data) else { return }
            DispatchQueue.main.async {
                self.receiveInlineFieldReply(reply, connection: receivedOn)
            }
        case .scopedFieldEdit:
            guard data.count <= 1024, let reply = Wire.decode(ScopedFieldEditReply.self, from: data) else { return }
            let from = receivedOn
            DispatchQueue.main.async {
                guard self.connection === from, let target = self.scopedFieldTarget, reply.token == target.token else { return }
                self.finishScopedFieldInsertion(target: target, outcome: reply.outcome)
            }
        case .goodbye:
            // Why the Mac is about to close this connection: the words, and whether to reconnect
            // (GoodbyePolicy, when the connection ends). One that does not decode is a reason this
            // build does not know: its own words, and no reconnect.
            let goodbye = Wire.decode(Goodbye.self, from: data) ?? Goodbye(reason: "")
            let from = receivedOn
            let recordedRemoval = pairedConnection && goodbye.reason == Goodbye.removed && link.recordRemoval(on: from)
            fileWireLock.withLock {
                guard connection === from else { return }
                uploadWireOwner = nil
                uploadWireGrant = nil
                uploadWireRevision &+= 1
                fileWireOwner = nil
                fileWireEnded = ObjectIdentifier(from)
            }
            macTerminalOfferLock.withLock {
                if connection === from { macTerminalOfferOwner = nil }
            }
            DispatchQueue.main.async {
                guard self.connection === from else { return }
                if recordedRemoval, self.finishIfOwnerRemoved(from) { return }
                self.macTerminalOffered = false
                self.macTerminalResumeOffered = false
                self.macTerminalPersistenceOffered = false
                let reconnecting = goodbye.reason == Goodbye.windowSwitch || goodbye.reason == Goodbye.siblingFollow
                    || goodbye.reason == Goodbye.restarting
                self.closeMacTerminal(sendClose: false, preserveVisibility: reconnecting)
                self.goodbye = goodbye
                self.appleUpdateOffered = false
                if self.appleUpdateRequest != nil { self.endAppleUpdate("The update connection ended.") }
                self.fileReceiver.interrupt()
                self.fileSender.clear()
                self.hostFileReceiveOffered = false
                if self.linkMove?.owner === from {
                    self.endSession()
                    from.cancel()
                }
            }
        case .clipboard:
            // Text or an image copied on the Mac (StreamClient+Clipboard): written to this device's clipboard
            // while its switch is on. Decoded once, off the main thread and off this connection's queue, in
            // order (an image is up to 11 MB of JSON: #300's D7). Check the originating socket and current
            // pairing before touching the pasteboard.
            Self.clipboardDecoding.async {
                let clip = Wire.decode(Clipboard.self, from: data)
                DispatchQueue.main.async {
                    guard self.connected, self.connection === receivedOn,
                          !pairedConnection || self.pairedMacIsCurrent else { return }
                    self.receiveClipboard(clip)
                }
            }
        case .macMenu:
            // The Mac's menus: a top level, or the answer to one of this connection's kind 27s or 25s
            // (MacMenuState). One that does not decode is dropped: its completion times out.
            guard let menu = Wire.decode(MacMenu.self, from: data) else { return }
            DispatchQueue.main.async {
                // A replaced connection's answer must not settle, or describe, the next one's menus.
                guard self.connection === receivedOn else { return }
                self.receiveMenus(menu)
            }
        default:
            break // client → host kinds, and anything a newer host invents
        }
    }

    // MARK: - Measurement (on `queue`)

    /// Starts the one-second windows and the pings for `c`, dropping whatever an earlier connection
    /// left behind, and its liveness from now. On `queue`, from the connection's ready state.
    private func startMeasuring(_ c: NWConnection, remote: Bool) {
        guard c === connection else { return }   // replaced while connecting
        stopMeasuring()
        windowOpenedAt = CACurrentMediaTime()
        lastReceivedAt = windowOpenedAt
        worstRecentRttMs = nil
        unviableSince = nil
        remoteOnQueue = remote
        let window = DispatchSource.makeTimerSource(queue: queue)
        window.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(10))
        window.setEventHandler { [weak self, weak c] in
            guard let self, let c else { return }
            self.closeWindow(of: c)
        }
        window.resume()
        windowTimer = window
        let ping = DispatchSource.makeTimerSource(queue: queue)
        ping.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval, leeway: .milliseconds(5))
        ping.setEventHandler { [weak self, weak c] in
            guard let self, let c else { return }
            self.sendPing(on: c)
        }
        ping.resume()
        pingTimer = ping
    }

    /// On `queue`.
    private func stopMeasuring() {
        windowTimer?.cancel()
        windowTimer = nil
        pingTimer?.cancel()
        pingTimer = nil
        frameCounter = 0
        frameAgeSamples.removeAll()
        rttSamples.removeAll()
    }

    /// Closes the open window and publishes it. On `queue`, once a second.
    private func closeWindow(of c: NWConnection) {
        guard c === connection else { return }   // replaced or gone: not this session's numbers
        let now = CACurrentMediaTime()
        let elapsed = now - windowOpenedAt
        windowOpenedAt = now
        // Per second of the window's real length, which is a second unless the app was suspended.
        let fps = elapsed > 0 ? Int((Double(frameCounter) / elapsed).rounded()) : frameCounter
        let audio = sound.takeSecond()
        let stats = LinkStats(fps: fps, frameAge: MedianMax(frameAgeSamples), rtt: MedianMax(rttSamples),
                              soundBehindMs: audio.map { $0.behindMs ?? -1 }, soundLate: audio?.late)
        frameCounter = 0
        frameAgeSamples.removeAll(keepingCapacity: true)
        rttSamples.removeAll(keepingCapacity: true)
        if let rtt = stats.rtt { worstRecentRttMs = Double(rtt.max) }
        sound.rtt(median: stats.rtt?.median)
        DispatchQueue.main.async {
            guard self.connection === c else { return }   // torn down meanwhile: stay nil
            self.linkStats = stats
            if let rtt = stats.rtt {
                self.lastRttMaxMs = rtt.max   // for the settings timeout
                self.recentRttMedians = Array((self.recentRttMedians + [rtt.median]).suffix(5))
            }
            let slow = self.remoteRoute != nil && Self.isSlowLink(self.recentRttMedians)
            if slow != self.slowLink { self.slowLink = slow }
        }
    }

    /// The slow-link test: five seconds' round-trip medians whose median is over 250 ms. Judged by
    /// round trip, because a still window legitimately sends no frames; seconds without a pong do
    /// not count either way.
    static func isSlowLink(_ medians: [Int]) -> Bool {
        guard medians.count >= 5 else { return false }
        return medians.suffix(5).sorted()[2] > 250
    }

    /// Liveness, on every route: nothing received for `livenessFloor` seconds, or four times the
    /// worst recent round trip on a slow link, and the connection is gone; a remote path that has
    /// not been viable for `viabilityLimit` seconds too. Checked at each ping. On `queue`.
    private func checkLiveness(_ c: NWConnection) -> Bool {
        if backgroundLivenessPaused { return true }
        let now = CACurrentMediaTime()
        let floor = remoteOnQueue ? 16.0 : Self.livenessFloor
        let mult = remoteOnQueue ? 6.0 : 4.0
        let limit = max(floor, mult * (worstRecentRttMs ?? 0) / 1000)
        let silent = now - lastReceivedAt > limit
        let unviable = remoteOnQueue && unviableSince.map { now - $0 > max(Self.viabilityLimit, 8.0) } == true
        guard silent || unviable else { return true }
        print(silent ? "connection silent for \(Int(now - lastReceivedAt)) s: lost" : "connection not viable for 8 s: lost")
        connectionLost(c)
        c.cancel()
        return false
    }

    /// Returning to the foreground is never a loss by itself: the pings stopped while suspended, so
    /// neither the silence (`lastReceivedAt`) nor the pongs that did not come back meanwhile
    /// (`lastPongAt`) say anything of the connection or its path. The pongs matter over the cable:
    /// the network browser made again on the return (`cameForward`) can list the Mac on Wi-Fi alone in
    /// its first report, and with a pong from before the trip DiscoveryPolicy.pathGone would move a
    /// working cable session to Wi-Fi, then back once the cable is listed again (issue #69's review).
    /// Main thread.
    func resetLiveness() {
        lastPongAt = ProcessInfo.processInfo.systemUptime
        queue.async { [weak self] in
            guard let self else { return }
            self.lastReceivedAt = CACurrentMediaTime()
            self.unviableSince = nil
        }
    }

    /// On `queue`. Stamped with the monotonic clock: a wall-clock correction between a ping and its
    /// pong would otherwise land in the round trip.
    private func sendPing(on c: NWConnection) {
        // A connection already closed sends nothing, and is not declared lost again at each ping:
        // while a move carries its session on (`rescue`) it stays the session's until the move
        // takes over or ends, and its liveness would otherwise report it lost four times a second.
        // Its own state handler has already reported the close (`connectionLost`).
        switch c.state {
        case .cancelled, .failed: return
        default: break
        }
        guard c === connection, checkLiveness(c) else { return }
        if creditConnection === c {
            let now = CACurrentMediaTime()
            sendViewerCredit(on: c, now: now)
            if viewerCredit?.shouldRequestKeyframe(now: now) == true {
                let request = StreamMessage(kind: .keyframeRequest, timestamp: Date().timeIntervalSince1970,
                                            isKeyframe: false, payload: Data())
                link.sendControl(request.serialized(), on: c)
            }
        }
        var payload = Data(capacity: 8)
        var v = CACurrentMediaTime().bitPattern.bigEndian
        Swift.withUnsafeBytes(of: &v) { payload.append(contentsOf: $0) }
        let message = StreamMessage(kind: .ping, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: payload)
        link.sendControl(message.serialized(), on: c)
    }
}

// MARK: - Host settings

extension StreamClient {
    /// A control's action: its field set to an absolute value. Sends only what changes what is
    /// shown, and nothing before this connection's first state (an older Mac never sends one).
    /// Nothing else ever sends a change: not a connect, not a broadcast, not an `onChange`. Main thread.
    func changeSettings(_ change: HostSettingsChange) {
        guard !hostScopedWindow else { return }
        noteAction()
        // The move home carries a session whose remote connection went (`rescue`): a pick now was
        // made against the away state, and held it would reach the Mac on the home connection.
        guard !(sessionDead && moveHomeUnderWay) else { return }
        guard let out = settings.pick(change, token: settingsToken, now: ProcessInfo.processInfo.systemUptime) else { return }
        settingsToken += 1
        settingsProblem = nil
        send(.changeSettings, payload: Wire.encode(out))
        scheduleSettingsExpiry()
        #if DEBUG
        if connection == nil { mockAnswer(out) }
        #endif
    }

    /// A state from the Mac: a broadcast, or the answer to one of this device's picks. Main thread.
    private func receiveSettings(_ state: HostSettingsState) {
        #if DEBUG
        let linkBefore = settings.host?.link
        #endif
        let refused = settings.receive(state)
        if let fps = state.stream?.fps { sound.setStreamFPS(fps) }
        microphoneStateChanged(state.microphone)
        if state.answering != nil { settingsProblem = nil }
        if !refused.isEmpty { settingsRefusals += 1 }
        scheduleSettingsExpiry()
        rememberDirectWireless(state)
        #if DEBUG
        logLink(from: linkBefore, to: state.link)
        #endif
    }

    #if DEBUG
    /// The console's link lines (docs/remote-bundle-plan.md §6.8), on a change of the Mac's report
    /// only: "link: behind (cannot carry Pro; suggesting Low · Standard)", "link: stalled (…)",
    /// "link: keeping up".
    private func logLink(from old: LinkReport?, to new: LinkReport?) {
        guard old?.state != new?.state || old?.suggestedBitrate != new?.suggestedBitrate
                || old?.suggestedCaptureScale != new?.suggestedCaptureScale else { return }
        guard let new else {
            print("link: keeping up")
            return
        }
        let quality = QualityPreset.name(forBitrate: new.bitrate)
        guard new.isBehind else {
            print("link: \(new.state) (cannot carry \(quality); the Mac's alone: nothing shown)")
            return
        }
        let suggesting = AwayCopy.suggestion(new).map { "suggesting \($0.title)" } ?? "nothing lower to suggest"
        print("link: behind (cannot carry \(quality); \(suggesting))")
    }
    #endif

    /// Direct Wireless as this Mac last reported it, for discovery (DiscoveryPolicy.remember): every
    /// state carries it. Keyed by the Bonjour name this connection was made to, which is what the
    /// policy compares with the browsers' results, not the window list's Mac name: Bonjour renames
    /// a registration that clashes ("Mac (2)") while the window list still says "Mac", and that Mac
    /// would then look missing from the network at every launch. A connection by address
    /// (-SillConnect) has no such name and teaches nothing, and neither do the DEBUG mock's answers
    /// (no connection). Main thread.
    private func rememberDirectWireless(_ state: HostSettingsState) {
        guard let c = connection, case .service(let name, _, _, _) = c.endpoint else { return }
        let next = DiscoveryPolicy.remember(directWirelessMacs, mac: name, directWireless: state.settings.directWireless)
        guard next != directWirelessMacs else { return }
        directWirelessMacs = next
        UserDefaults.standard.set(next, forKey: Self.directWirelessMacsKey)
        updateDiscovery()
    }

    /// How long a pick waits for its answer: 4 s, or four round trips on a slow link (a Mac
    /// reached from afar), counting the worst round trip of the last second that measured one; an
    /// RTT not measured yet counts as 4 s.
    private var settingsTimeout: Double { lastRttMaxMs.map { max(4, 4 * Double($0) / 1000) } ?? 4 }

    /// Arms the timeout check for the oldest pending pick, replacing any armed one.
    private func scheduleSettingsExpiry() {
        settingsExpiry?.cancel()
        settingsExpiry = nil
        guard let oldest = settings.pending.values.map(\.sentAt).min() else { return }
        let work = DispatchWorkItem { [weak self] in self?.expireSettings() }
        settingsExpiry = work
        let due = oldest + settingsTimeout + 0.05 - ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, due), execute: work)
    }

    /// Picks the Mac never answered go back to its value, with the problem shown inline.
    private func expireSettings() {
        #if DEBUG
        if mockFrozen { return }
        #endif
        if settings.expire(now: ProcessInfo.processInfo.systemUptime, timeout: settingsTimeout) {
            settingsProblem = "\(macName.isEmpty ? "The Mac" : macName) didn’t answer. Try again."
        }
        scheduleSettingsExpiry()   // a later pick, or a timeout that grew with the RTT
    }

    #if DEBUG
    /// The layout harness has no Mac: answer a pick after 0.35 s the way a host would, over the
    /// mock's state at that moment, refusing the virtual display where the mock has none, and Direct
    /// Wireless on a session it says is not paired. The readout follows as a restart would make it.
    /// Nothing under `mockFrozen`.
    private func mockAnswer(_ out: HostSettingsChange) {
        guard !mockFrozen else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.connection == nil, var state = self.settings.host else { return }
            var ok = out
            if ok.virtualDisplay == true, !state.virtualDisplayAvailable { ok.virtualDisplay = nil }
            if !state.takesDirectWireless || self.remoteRoute != nil { ok.directWireless = nil }
            let before = state.settings
            state.settings = ok.applied(to: before)
            if var stream = state.stream {
                stream.mbps = state.settings.bitrate * stream.fps / 60 / 1_000_000
                if !state.softwareEncoder, state.settings.captureScale != before.captureScale {
                    let f = state.settings.captureScale / before.captureScale
                    stream.width = Int(Double(stream.width) * f) & ~1
                    stream.height = Int(Double(stream.height) * f) & ~1
                }
                state.stream = stream
            }
            state.answering = out.token
            self.receiveSettings(state)
        }
    }

    /// `-SillConnect host:port`: connect straight to an address, through the home door. The
    /// synthetic test hosts stay off Bonjour, so this is how the simulator reaches `SillHost
    /// --synthetic` and the bare `SillMenuBar --synthetic` (`address(argument:)` reads it). It never
    /// saves anything by itself. If such a connection drops, the reconnect timer looks for it on
    /// Bonjour, never finds it and backs off to 10 s (or, when its kind 18 named a saved Mac, dials
    /// that Mac remotely).
    ///
    /// An address has no TXT record, so `-SillHomeDoor paired|open|plain` says what it counts as
    /// (docs/home-pairing-plan.md §7.9), as a tap on a row with that door: `plain` (the default) a
    /// plain door, as before; `paired` the one saved Mac when exactly one is saved (dialed pinned,
    /// as its row would be; also a later launch), else an unsaved Mac whose door requires pairing
    /// (the ask); `open` that saved Mac, else an unsaved Mac on an open door (any key).
    func connectFromLaunchArgument() {
        guard let raw = UserDefaults.standard.string(forKey: "SillConnect"),
              let address = Self.address(argument: "SillConnect") else { return }
        var trust = DiscoveryPolicy.HomeTrust.plain
        var macID: String?
        if Self.testHomeDoor != .plain {
            let one = savedMacs.count == 1 ? savedMacs[0] : nil
            let decision = DiscoveryPolicy.homeDial(door: Self.testHomeDoor, saved: one != nil, revoked: one?.revoked == true,
                                                    homeTLS: one?.homeTLS == true, debug: true, tap: true, newKey: one?.newKey == true)
            print("home: -SillConnect \(raw) counts as a \(Self.testHomeDoor) door\(one.map { " of \($0.name) (saved)" } ?? ""): \(decision)")
            if case .ask(let pinned) = decision {
                startAsk(HomeAsk(target: HomeDialer.Target(endpoint: address, label: raw), name: raw, cableRow: false,
                                 savedID: pinned ? one?.macID : nil, tagNamed: true,
                                 replaces: one?.newKey == true ? one?.macID : nil))
                return
            }
            guard let t = DiscoveryPolicy.sessionTrust(decision, savedPin: one?.fingerprintData) else { return }
            trust = t
            macID = decision == .pinned ? one?.macID : nil
        }
        if let test = Self.wiredTest {
            print("dialing \(raw) on \(test) (wired test)")
            connect(to: test, name: raw, macID: macID, fallback: address, trust: trust)
        } else {
            connect(to: address, name: raw, macID: macID, trust: trust)
        }
    }

    /// `-SillHomeDoor paired|open|plain`: what a `-SillConnect` address, and the rows the move and
    /// path tests list, count as (§7.9). `plain` unless given.
    static var testHomeDoor: DiscoveryPolicy.HomeDoor {
        switch UserDefaults.standard.string(forKey: "SillHomeDoor") {
        case "paired": return .pairingRequired
        case "open": return .open
        default: return .plain
        }
    }

    /// `-SillWiredTest host:port`: the fallback of a wired dial, under test in the simulator against
    /// a synthetic host. `-SillConnect`'s dial, any network row's (each counts as Wired; a Direct or
    /// Remote row's never) and a move's under `-SillMoveTest` go to that address first, the way a
    /// "Wired" row's goes to its cable, with the address they would have dialled as the fallback:
    /// `192.0.2.1:9` (TEST-NET-1, never answers) is given up after DiscoveryPolicy.wiredWait,
    /// `127.0.0.1:1` (nothing listens) at once.
    private static let wiredTest = address(argument: "SillWiredTest")

    /// A `host:port` launch argument as an address (`address(_:)`).
    private static func address(argument key: String) -> NWEndpoint? {
        UserDefaults.standard.string(forKey: key).flatMap(address(_:))
    }

    /// `host:port` as an address (a launch argument's, `-SillPathTest`'s `wifi=` and `cable=`,
    /// `-SillMoveTest`'s `to:`): by the strict address parser, so `[::1]:P` works (a split at the
    /// last colon broke IPv6), else, for what the parser refuses, split at the last colon as
    /// before, so a scoped link-local address works too (`fe80::…%en0:P`: a zone means nothing to a
    /// saved address, which the parser is for, and everything to a test on this Mac's own link).
    private static func address(_ raw: String) -> NWEndpoint? {
        if case .success(let address) = AddressParser.parse(raw), let number = address.port,
           let port = NWEndpoint.Port(rawValue: UInt16(number)) {
            return .hostPort(host: NWEndpoint.Host(address.host), port: port)
        }
        guard let colon = raw.lastIndex(of: ":"),
              let number = UInt16(raw[raw.index(after: colon)...]),
              let port = NWEndpoint.Port(rawValue: number) else { return nil }
        return .hostPort(host: NWEndpoint.Host(String(raw[..<colon])), port: port)
    }
    #endif
}

// MARK: - The Mac's menus

extension StreamClient {
    /// The subscription: a kind 27 without an id, once per connection at its first window list (and
    /// on a move's new connection). The Mac then sends its top level and every later one; a Mac from
    /// before the menus skips it and sends nothing, so no Menus button shows. Main thread.
    func subscribeToMenus() {
        send(.fetchMenu, payload: Wire.encode(FetchMenu(token: nextMenuToken())))
    }

    /// A menu of the top level opened, in the iPad's bar or the Menus button's pull-down: built as
    /// `id` under `title` from the top level of `builtVersion` (another session's, perhaps), it asks
    /// by its title when the current top level's menu there has another (MacMenuState rule 11),
    /// since UIKit rebuilds the bar lazily. With no menu of that title now, the menus changed, and
    /// the bar is asked for a rebuild again. `completion` runs once, on the main queue. Main thread.
    func fetchTopMenu(id: String, title: String, builtVersion: Int, completion: @escaping (MacMenuState.Content) -> Void) {
        guard let current = menus.version else { completion(.message(MacMenuState.notConnected)); return }
        guard let asked = menus.barMenuID(builtID: id, title: title) else {
            #if DEBUG
            print("menubar: \(title) was built from version \(builtVersion); version \(current) has none")
            #endif
            completion(.message(MacMenuState.changedNote))
            MacMenuHub.shared.menusChanged(self)
            return
        }
        #if DEBUG
        if builtVersion != current || asked != id { print("menubar: \(title) was built from version \(builtVersion) as \(id); asked as \(asked) in version \(current)") }
        #endif
        // The scoped host reserves this heading for controls on the active window.
        let quitScope = asked == "1000" && title == "Shared Window" ? quitSharedAppScope : nil
        fetchMenu(id: asked, version: current, title: title, quitScope: quitScope, completion: completion)
    }

    /// A submenu of a fetched menu opened: asked in the version its row came in. Main thread.
    func fetchMenu(_ row: MacMenuState.Row, completion: @escaping (MacMenuState.Content) -> Void) {
        guard let id = row.id else { completion(.message(MacMenuState.changedNote)); return }
        fetchMenu(id: id, version: row.version, title: row.title, completion: completion)
    }

    private func fetchMenu(id: String, version: Int?, title: String, quitScope: String? = nil,
                           completion: @escaping (MacMenuState.Content) -> Void) {
        menuKey += 1
        let key = menuKey
        let token = menuToken
        let now = ProcessInfo.processInfo.systemUptime
        let quitOwner = quitScope == nil ? nil : connection
        switch menus.fetch(id, title: title, version: version, key: key, token: token, now: now,
                           quitSharedAppEpoch: quitOwner.map { _ in quitSharedAppEpoch }) {
        case .send(let request):
            menuToken += 1
            menuCompletions[key] = completion
            #if DEBUG
            menuAsked[key] = (title, id, now)
            #endif
            if let quitScope, let quitOwner {
                let payload = ScopedWindowSwitch.encode(Wire.encode(request), scope: quitScope)
                let message = StreamMessage(kind: .fetchMenu, timestamp: Date().timeIntervalSince1970,
                                            isKeyframe: false, payload: payload)
                _ = link.sendOnCurrent(message.serialized(), connection: quitOwner)
            } else {
                send(.fetchMenu, payload: ScopedWindowSwitch.encode(Wire.encode(request), scope: scopedWindowSwitch))
            }
            scheduleMenusExpiry()
            #if DEBUG
            if connection == nil { mockAnswer(request) }
            #endif
        case .joined:
            menuCompletions[key] = completion
            #if DEBUG
            menuAsked[key] = (title, id, now)
            #endif
        case .settled(let content):
            completion(content)
        }
    }

    /// An item chosen in a menu: a kind 25 with the version its row came in and the title shown, or
    /// a refusal told at once (the app not answering on the Mac). Main thread.
    func pressMenuItem(_ row: MacMenuState.Row) {
        guard !manualInputWaiting else { return }
        if row.action != nil {
            guard quitSharedAppConfirmation == nil, canRequestQuitSharedApp(row),
                  let owner = connection, let scope = quitSharedAppScope else { return }
            quitSharedAppConfirmation = QuitSharedAppConfirmation(row: row, owner: owner, source: active, scope: scope)
            return
        }
        switch menus.press(row, token: menuToken) {
        case .send(let request)?:
            menuToken += 1
            onCaretMayMove?()
            sendAfterInput(.pressMenuItem, ScopedWindowSwitch.encode(Wire.encode(request), scope: scopedWindowSwitch))
            #if DEBUG
            print("menus: chose \(row.title) (\(request.id ?? ""))")
            if connection == nil { mockAnswer(request) }
            #endif
        case .refused(let refusal)?:
            menuRefused(refusal)
        case nil:
            break
        }
    }

    private var quitSharedAppScope: String? {
        guard acceptsScopedWindowInput, case .window = active, let scope = scopedWindowSwitch,
              scopedPictureScope == scope, pendingScopedSwitch == nil,
              !appInBackground, !lockView, pairedMacIsCurrent, goodbye == nil, macSignIn == nil,
              macTerminal == nil, fileReceiver.export == nil, connection?.state == .ready else { return nil }
        return scope
    }

    var showsSharedWindowActions: Bool { quitSharedAppScope != nil }

    /// Resolve the command from the Mac’s current shared-window controls. The captured session,
    /// window and menu epoch must still agree when the asynchronous reply returns.
    func requestSharedWindowAction(quit: Bool, owner: NWConnection?, scope: String?, windowID: UInt32?) {
        guard let owner, connection === owner, let scope, quitSharedAppScope == scope,
              let windowID, active == .window(windowID) else { return }
        let source = StreamSource.window(windowID)
        let epoch = quitSharedAppEpoch
        guard let version = menus.version,
              let top = menus.menus.first(where: { $0.id == "1000" && $0.title == "Shared Window" }),
              let id = top.id else {
            subscribeToMenus()
            windowPickerProblem = "The Mac hasn’t offered controls for this window. Check Accessibility on the Mac and open Session controls again."
            return
        }
        let current: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.connection === owner && self.active == source && self.quitSharedAppScope == scope
                && self.quitSharedAppEpoch == epoch && self.menus.version == version && !self.menus.stale
        }
        fetchTopMenu(id: id, title: top.title, builtVersion: version) { [weak self] content in
            guard let self, current() else { return }
            guard case .sections(let sections, _) = content,
                  let action = sections.lazy.flatMap({ $0 }).first(where: {
                      $0.kind == .item && $0.enabled
                          && (quit ? self.canRequestQuitSharedApp($0) : ($0.action == nil && $0.title == "Close Shared Window"))
                  }) else {
                if case .message(let note) = content { self.windowPickerProblem = note }
                else { self.windowPickerProblem = "That action isn’t available for the current window." }
                return
            }
            if quit { self.pressMenuItem(action) }
            else { self.sendScopedMenuPress(action, owner: owner, scope: scope, stillCurrent: current) }
        }
    }

    func canRequestQuitSharedApp(_ row: MacMenuState.Row) -> Bool {
        row.action == .quitSharedApp(epoch: quitSharedAppEpoch) && row.enabled
            && row.version == menus.version && !menus.stale && quitSharedAppScope != nil
    }

    func dismissQuitSharedApp() {
        if quitSharedAppConfirmation != nil { quitSharedAppConfirmation = nil }
    }

    func invalidateQuitSharedApp() {
        quitSharedAppEpoch &+= 1
        dismissQuitSharedApp()
    }

    func confirmQuitSharedApp(id: UUID) {
        guard let confirmation = quitSharedAppConfirmation, confirmation.id == id else { return }
        dismissQuitSharedApp()
        guard ownsQuitSharedApp(confirmation) else { return }
        sendScopedMenuPress(confirmation.row, owner: confirmation.owner, scope: confirmation.scope) { [weak self] in
            self?.ownsQuitSharedApp(confirmation) == true
        }
    }

    private func sendScopedMenuPress(_ row: MacMenuState.Row, owner: NWConnection, scope: String,
                                     stillCurrent: @escaping () -> Bool) {
        onCaretMayMove?()
        // Order the press after any composed input. Never move a window command to another connection.
        queue.async { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, stillCurrent(),
                      case .send(let request)? = self.menus.press(row, token: self.menuToken) else { return }
                self.menuToken += 1
                let payload = ScopedWindowSwitch.encode(Wire.encode(request), scope: scope)
                let message = StreamMessage(kind: .pressMenuItem, timestamp: Date().timeIntervalSince1970,
                                            isKeyframe: false, payload: payload)
                _ = self.link.sendOnCurrent(message.serialized(), connection: owner)
            }
        }
    }

    private func ownsQuitSharedApp(_ confirmation: QuitSharedAppConfirmation) -> Bool {
        connection === confirmation.owner && active == confirmation.source
            && quitSharedAppScope == confirmation.scope && canRequestQuitSharedApp(confirmation.row)
    }

    /// A kind 24 from the Mac, on this connection. Main thread.
    private func receiveMenus(_ m: MacMenu) {
        let (done, topChanged, refusal) = menus.receive(m, now: ProcessInfo.processInfo.systemUptime)
        finishMenus(done)
        if topChanged {
            invalidateQuitSharedApp()
            #if DEBUG
            let count = menus.menus.count
            let what = count == 0 && menus.app == nil ? "none" : "\(menus.app ?? "?"), \(count) menu\(count == 1 ? "" : "s")"
            print("menus: \(what) (version \(menus.version.map(String.init) ?? "?"))"
                  + (menus.stale ? ", stale" : "") + (menus.note.map { ": \($0)" } ?? ""))
            pressFromLaunchArgument()
            #endif
            MacMenuHub.shared.menusChanged(self)
        }
        if let refusal { menuRefused(refusal) }
        scheduleMenusExpiry()
    }

    /// A choice not made: the warning haptic (iPhones; an iPad has no Taptic Engine) and VoiceOver's
    /// announcement. Nothing on screen: the Mac's picture says what happened (plan's Q9).
    private func menuRefused(_ refusal: MacMenuState.Refusal) {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        UIAccessibility.post(notification: .announcement, argument: refusal.announcement)
        #if DEBUG
        print(refusal.byMac ? "menus: the Mac refused \(refusal.title) (\(refusal.id)): \(refusal.note)"
                            : "menus: not sent: \(refusal.title) (\(refusal.id)): \(refusal.note)")
        #endif
    }

    /// Runs the completions `menus` settled, each once.
    private func finishMenus(_ done: [MacMenuState.Done]) {
        for d in done {
            #if DEBUG
            if let asked = menuAsked.removeValue(forKey: d.key) {
                let ms = Int(((ProcessInfo.processInfo.systemUptime - asked.at) * 1000).rounded())
                switch d.content {
                case .sections(let sections, let more):
                    let items = sections.flatMap { $0 }.filter { $0.kind != .note }.count
                    print("menus: \(asked.title) (\(asked.id)) in \(ms) ms, \(items) item\(items == 1 ? "" : "s")" + (more > 0 ? ", \(more) more" : ""))
                case .message(let text):
                    print("menus: \(asked.title) (\(asked.id)) after \(ms) ms: \(text)")
                }
            }
            #endif
            menuCompletions.removeValue(forKey: d.key)?(d.content)
        }
    }

    /// How long an opened menu waits for the Mac: 4 s, or four of the worst recent round trips on a
    /// slow link, as a settings pick does.
    private var menusTimeout: Double { settingsTimeout }

    /// Arms the timeout check for the oldest waiting fetch, replacing any armed one.
    private func scheduleMenusExpiry() {
        menusExpiry?.cancel()
        menusExpiry = nil
        guard let oldest = menus.oldestWait else { return }
        let work = DispatchWorkItem { [weak self] in self?.expireMenus() }
        menusExpiry = work
        let due = oldest + menusTimeout + 0.05 - ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, due), execute: work)
    }

    /// Menus the Mac never answered: "‹Mac› didn’t answer. Open the menu again."
    private func expireMenus() {
        finishMenus(menus.expire(now: ProcessInfo.processInfo.systemUptime, timeout: menusTimeout, mac: macName))
        scheduleMenusExpiry()
    }

    /// The connection ended: every open menu says "Not connected.", and nothing of the Mac's menus is
    /// kept. From `tearDown`. Main thread.
    func resetMenus() {
        invalidateQuitSharedApp()
        finishMenus(menus.reset())
        // Every completion is the state's, so none is left; one that were would wait for ever.
        let left = menuCompletions
        menuCompletions = [:]
        for (_, completion) in left { completion(.message(MacMenuState.notConnected)) }
        menusExpiry?.cancel()
        menusExpiry = nil
        #if DEBUG
        menuAsked = [:]
        #endif
        MacMenuHub.shared.menusChanged(self)
    }

    /// A move handed the session to its new connection (`finishMove`): what waits settles, and the
    /// new connection subscribes. Main thread.
    func menusMoved() {
        finishMenus(menus.connectionReplaced())
        scheduleMenusExpiry()
        subscribeToMenus()
    }

    private func nextMenuToken() -> Int {
        defer { menuToken += 1 }
        return menuToken
    }

    #if DEBUG
    /// The harness's menus: the mock Mac's top level, as if the Mac had sent it on this connection.
    func showMockMenus(_ mock: MockCatalog.MacMenus) {
        mockMenus = mock
        receiveMenus(mock.topLevel)
    }

    /// The mock Mac answers a fetch after its delay (never, for `timeout`), as a host would.
    private func mockAnswer(_ request: FetchMenu) {
        guard let mock = mockMenus, let delay = mock.fetchDelay else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.connection == nil, self.mockMenus != nil else { return }
            self.receiveMenus(mock.answer(request))
        }
    }

    /// …and a choice after 0.2 s: pressed, or refused (`refuse`).
    private func mockAnswer(_ request: PressMenuItem) {
        guard let mock = mockMenus else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.connection == nil, self.mockMenus != nil else { return }
            self.receiveMenus(mock.answer(request))
        }
    }

    /// A menu or item by its titles from the top level ("File/Save"), each level fetched as a tap on
    /// it would fetch it: the harness's way to open a submenu or choose an item without a tap. The
    /// row, and the top level's version when it is one of the Mac's menus; nil when a title is not
    /// there.
    func resolveMenuPath(_ titles: [String], completion: @escaping ((row: MacMenuState.Row, topLevelVersion: Int?)?) -> Void) {
        guard let first = titles.first, let version = menus.version,
              let top = menus.menus.first(where: { $0.title == first }) else { completion(nil); return }
        var found: (row: MacMenuState.Row, topLevelVersion: Int?) = (top, version)
        func step(_ rest: ArraySlice<String>) {
            guard let next = rest.first else { completion(found); return }
            let open: (MacMenuState.Content) -> Void = { content in
                guard case .sections(let sections, _) = content,
                      let row = sections.flatMap({ $0 }).first(where: { $0.title == next }) else { completion(nil); return }
                found = (row, nil)
                step(rest.dropFirst())
            }
            if let v = found.topLevelVersion, let id = found.row.id {
                fetchTopMenu(id: id, title: found.row.title, builtVersion: v, completion: open)
            } else {
                fetchMenu(found.row, completion: open)
            }
        }
        step(titles.dropFirst())
    }

    /// Why the harness must not open menus by their path or choose an item in this session
    /// (`-SillMenusOpen 'File/…'`, `-SillMenuPress`), or nil when it may: the mock's menus, or the
    /// test app's (Scripts/menufixture.swift) through a test host, a session dialled to a loopback
    /// address whose Mac's window list gives no version (SillHost; Sill.app always gives one) and
    /// whose top level is menufixture's. Never a real Mac's menus: a choice there is made in whatever
    /// app it streams, and each menu opened is validated by that app.
    var menuHarnessRefusal: String? {
        guard connection != nil else { return nil }
        if let why = InputScript.refusal(endpoint: connection?.endpoint, hostVersion: hostVersion) {
            return why.replacingOccurrences(of: ", which posts input to this Mac", with: "")
        }
        guard menus.app == "menufixture" else { return "the menus are \(menus.app ?? "no app")'s, not the test app's (menufixture)" }
        return nil
    }

    /// `-SillMenuPress 'File/Save'`: once the first top level is in, the item at that path is chosen
    /// as a tap on it would choose it (the menus on the way fetched, the kind 25 sent), once per
    /// client. The harness cannot tap; against a synthetic host with SILL_TEST_MENU_PID this is the
    /// fixture's item pressed through the host. Only where `menuHarnessRefusal` lets it.
    private func pressFromLaunchArgument() {
        guard !menuPressArgumentDone, menus.version != nil, !menus.menus.isEmpty,
              let raw = UserDefaults.standard.string(forKey: "SillMenuPress"), !raw.isEmpty else { return }
        menuPressArgumentDone = true
        if let why = menuHarnessRefusal {
            print("menus: harness: -SillMenuPress \(raw) refused: \(why)")
            return
        }
        let path = raw.split(separator: "/").map { String($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.resolveMenuPath(path) { [weak self] found in
                guard let self else { return }
                guard let found, found.row.kind == .item else { print("menus: harness: nothing to choose at \(path.joined(separator: " › "))"); return }
                self.pressMenuItem(found.row)
            }
        }
    }
    #endif
}

private extension Data {
    func readBigEndianUInt64() -> UInt64 {
        var v: UInt64 = 0
        _ = Swift.withUnsafeMutableBytes(of: &v) { copyBytes(to: $0, from: startIndex..<(startIndex + 8)) }
        return UInt64(bigEndian: v)
    }
}
