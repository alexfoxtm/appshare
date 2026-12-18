import Foundation
import StreamProtocol

package enum WindowOwnerLaunch: Equatable, Sendable {
    case launchServices(Date)
    case kernel(seconds: UInt64, microseconds: UInt64)

    var dateForSorting: Date {
        switch self {
        case .launchServices(let date): return date
        case .kernel(let seconds, let microseconds):
            return Date(timeIntervalSince1970: Double(seconds) + Double(microseconds) / 1_000_000)
        }
    }
}

struct WindowIconSource: Equatable, Sendable {
    let pid: Int32
    let launch: WindowOwnerLaunch

    static func representatives(_ choices: [ViewerSingleWindow.Choice],
                                source: (String) -> Self?) -> [(id: String, owner: Self)] {
        let groups = Dictionary(grouping: choices, by: \.app)
        return choices.compactMap { choice in
            guard let group = groups[choice.app], group.first?.id == choice.id,
                  let owner = source(choice.id), group.allSatisfy({ source($0.id) == owner }) else { return nil }
            return (choice.id, owner)
        }
    }
}

/// What a device's pick (kind 202) may do in the one window it streams. Never asked at the Mac per pick:
/// pairing authorizes choosing an app (Alex, 2026-11-21), and the coordinator derives these from the Mac's
/// stored settings (`StreamCoordinator.pickerControls`): pointer and keyboard in that exact window, terminal
/// input narrowed to iTerm2, the clipboard under Share clipboard, the microphone under Use device
/// microphones, the Mac's default input only under its own opt-in, and the app's sound only to a session
/// that plays it, after it listens (kind 204).
package struct WindowPickerControls: Equatable, Sendable {
    package var pointer = false
    package var terminal = false
    package var clipboard = false
    package var microphone = false
    /// With the microphone: the Mac's default input is AppShare Microphone during this share (Mac-wide).
    package var defaultInput = false
    /// The picked app's sound back to the device for voice chat (kind 43), only to a session whose hello said
    /// it plays it (`Hello.scopedAudio`).
    package var appAudio = false
    package init(pointer: Bool = false, terminal: Bool = false, clipboard: Bool = false, microphone: Bool = false,
                 defaultInput: Bool = false, appAudio: Bool = false) {
        self.pointer = pointer; self.terminal = terminal; self.clipboard = clipboard; self.microphone = microphone
        self.defaultInput = defaultInput; self.appAudio = appAudio
    }
}

/// The Mac's standing word for device-side choice, set by Sill.app (nil in the CLI fixture, which never
/// offers kind 202). Only what no other setting already says.
package struct WindowPickerPolicy: Equatable, Sendable {
    /// Settings › Use device microphones › "Also make it the Mac's default input for apps chosen on a device".
    package var routeDefaultInput: Bool
    package init(routeDefaultInput: Bool = false) { self.routeDefaultInput = routeDefaultInput }
}

/// Device-side window choice, as pure state (no AppKit, no sockets) so the check can drive it. A paired,
/// pinned session's request is answered with a list at once (`lookup`, then `fill` with the catalog): no
/// approval at the Mac. Each offer belongs to one connection and one pinned key, names its choices by opaque
/// per-offer ids, pages in fixed order, expires, and is consumed by the first choose. A change of window by
/// the live recipient retires its socket and leaves one handoff for the same key and route, used once.
///
/// A pick in flight carries a ticket the grant checks after every await; Stop, lock, revocation and a manual
/// grant void it. One key at a time may have a pick in flight or a handoff (another key's request and choose
/// are ignored meanwhile); lists themselves are per session. A stale choose, a failed or unavailable grant,
/// and a voided pick end in `denied` (with a note when the Mac has one), the device's terminal answer until
/// it asks again; spacing and the denial's cooldown follow the key, not the socket, so a reconnect does not
/// reset them; both lapse on their own and their tables stay bounded.
package struct WindowPickerBroker {
    /// One choice as the Mac knows it. `windowID` 0 with `kind` `.app`: a running app instance, shown on pick.
    package struct Source: Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            /// A window on screen now.
            case window
            /// One exact window of a visible app, minimized now (unminimized on pick).
            case minimized
            /// An exact window reported outside the current on-screen set.
            case offscreen
            /// A running app instance for which the catalog has no exact window choice.
            case app(hidden: Bool)
            /// The paired device's exact last confirmed shared app, currently closed on the Mac.
            /// Offered only on page 0 when negotiated, and launched only on an explicit choose.
            case closedApp(bundlePath: String)
            /// A closed application from an explicitly requested installed catalog.
            case installedApp(bundlePath: String)

            /// Exact on-screen picks don't need to reveal or activate a running app.
            func allowsOwner(isRegular: Bool) -> Bool {
                switch self {
                case .window: return true
                case .minimized, .offscreen, .app: return isRegular
                case .closedApp, .installedApp: return false
                }
            }
        }
        package let windowID: UInt32
        package let pid: Int32
        package let launched: WindowOwnerLaunch
        /// The app's name as the device sees it (an instance sharing its name gets " (2)").
        package let app: String
        /// The window's exact title when disclosed; the grant requires it unchanged. Empty for `.app` and `.closedApp`.
        package let title: String
        package let bundleID: String
        package let kind: Kind
        var isExactWindow: Bool {
            switch kind {
            case .window, .offscreen, .minimized: return windowID != 0 && pid > 0
            case .app, .closedApp, .installedApp: return false
            }
        }
        /// The label the device sees for `title` (" · 2" on a duplicate within the instance).
        package let label: String
        /// The process that owns this choice when it is a helper folded under `bundleID`. Nil when
        /// `bundleID` is that process. The row stays the regular app; the pick uses this bundle.
        package let ownerBundleID: String?
        package init(windowID: UInt32, pid: Int32, launched: WindowOwnerLaunch, app: String, title: String, bundleID: String,
                     kind: Kind = .window, label: String? = nil, ownerBundleID: String? = nil) {
            self.windowID = windowID; self.pid = pid; self.launched = launched; self.app = app
            self.title = title; self.bundleID = bundleID; self.kind = kind
            self.label = label ?? Self.defaultLabel(kind: kind, title: title)
            self.ownerBundleID = ownerBundleID
        }

        static func defaultLabel(kind: Kind, title: String) -> String {
            switch kind {
            case .app(hidden: true): return "Hidden app"
            case .app(hidden: false), .closedApp, .installedApp: return ""
            case .window, .minimized, .offscreen: return title.isEmpty ? "Untitled window" : title
            }
        }

        /// The activation policy can change while the chooser is open. Identity follows the launch.
        func matchesOwner(bundle: String?, launchMatches: Bool) -> Bool {
            if isClosedApp { return false }
            return launchMatches && ownsProcess(bundle: bundle)
        }

        /// The live process owns this choice. A helper folded under the row matches `ownerBundleID`.
        /// A row with no process id also owns a helper whose bundle extends the row.
        func ownsProcess(bundle: String?) -> Bool {
            let live = bundle ?? ""
            if let ownerBundleID {
                return live.compare(ownerBundleID, options: .caseInsensitive) == .orderedSame
            }
            if bundleID.isEmpty { return live.isEmpty }
            if live == bundleID { return true }
            guard pid == -1 else { return false }
            return RunningApps.extends(live, parent: bundleID)
        }

        var detail: String? {
            switch kind {
            case .window: return nil
            case .minimized: return WindowPickerState.Choice.minimizedDetail
            case .offscreen: return WindowPickerState.Choice.offscreenDetail
            case .app(hidden: true): return "Hidden"
            case .app(hidden: false): return nil
            case .closedApp: return WindowPickerState.Choice.reopenDetail
            case .installedApp: return WindowPickerState.Choice.installedDetail
            }
        }

        var isClosedApp: Bool {
            launchPath != nil
        }

        var launchPath: String? {
            switch kind {
            case .closedApp(let path), .installedApp(let path): return path
            case .window, .minimized, .offscreen, .app: return nil
            }
        }

        /// The same running instance of the same app (or the same verified closed app).
        ///
        /// A process id is one instance. An app macOS lists with none (pid -1) is one row per bundle id,
        /// and helper windows folded under that row share it while each keeps its own process. A window
        /// of the app itself (no owner bundle) and a folded helper of that same bundle are that one row.
        /// Two positive-pid windows that are not a folded helper of each other stay separate.
        /// Bundle comparisons use the same case folding as `RunningApps.extends`.
        func sameInstance(_ other: Source) -> Bool {
            func sameBundle(_ left: String, _ right: String) -> Bool {
                let base = left.lowercased()
                return !base.isEmpty && base == right.lowercased()
            }
            if let a = launchPath, let b = other.launchPath {
                return sameBundle(bundleID, other.bundleID) && a == b
            }
            if isClosedApp || other.isClosedApp { return false }
            if pid > 0, pid == other.pid, launched == other.launched { return true }
            if sameBundle(bundleID, other.bundleID) {
                if ownerBundleID != nil, other.ownerBundleID != nil { return true }
                if (pid == -1 && other.ownerBundleID != nil) || (other.pid == -1 && ownerBundleID != nil) {
                    return true
                }
                let ownWindow = pid > 0 && ownerBundleID == nil
                let otherOwn = other.pid > 0 && other.ownerBundleID == nil
                if (ownWindow && other.ownerBundleID != nil) || (otherOwn && ownerBundleID != nil) { return true }
            }
            guard pid == other.pid, launched == other.launched else { return false }
            return pid > 0 || sameBundle(bundleID, other.bundleID)
        }
    }

    /// Which icon slot a running choice uses. A folded helper is keyed by the row's bundle id, so the
    /// helper process's icon is not loaded. A pid greater than 0 with no owner bundle is that process.
    /// A pid of -1 is the bundle, so two such apps do not share one slot. pid 0 is not a running app.
    package enum IconKey: Equatable, Sendable {
        case pid(Int32)
        case bundle(String)
    }

    package static func iconKey(for source: Source) -> IconKey? {
        guard !source.isClosedApp else { return nil }
        if source.ownerBundleID != nil {
            let id = source.bundleID.lowercased()
            guard !id.isEmpty else { return nil }
            return .bundle(id)
        }
        if source.pid > 0 { return .pid(source.pid) }
        if source.pid == -1 {
            let id = source.bundleID.lowercased()
            guard !id.isEmpty else { return nil }
            return .bundle(id)
        }
        return nil
    }

    /// A pick in flight: valid while it is the key's current one.
    package struct Ticket: Equatable, Hashable, Sendable {
        package let id: UUID
        package let key: Data
    }

    /// `lookup`: list the Mac's choices and `fill` this request. `paged`: the session's live offer shows
    /// another page; publish it.
    package enum RequestOutcome: Equatable { case ignored, lookup(UUID), paged }
    package enum ChooseOutcome: Equatable { case ignored, refused, grant(Source, Ticket) }

    package static let requestSpacing: TimeInterval = 1
    /// The host republishes a waiting chooser about this often when its catalog changed.
    package static let pushSpacing: TimeInterval = 1
    package static let deniedCooldown: TimeInterval = 3
    /// How long `denied` stays in the key's list before it says available again.
    package static let deniedShown: TimeInterval = 60
    /// A lookup that never came back (the catalog hung) ends quietly after this.
    package static let lookupTimeout: TimeInterval = 15
    package static let offerLifetime: TimeInterval = 120
    package static let handoffLifetime: TimeInterval = 20
    /// A pick in flight that never finished (a grant that hung) frees the slot after this.
    // Both native viewers wait 20 seconds for a pick to become a stream.
    package static let pickLifetime: TimeInterval = 20
    static let timeoutNote = "The Mac took too long to open this app. Choose it again to retry."
    /// Bound on the per-key spacing and denial tables.
    package static let maxKeys = 64
    /// Most choices one offer holds (its pages).
    package static var maxListed: Int { WindowPickerState.maxChoices * WindowPickerState.maxPages }

    private struct Offer {
        let id: UUID
        let choices: [(id: UUID, source: Source)]
        /// Each running instance's opaque id in this offer, by its position in `choices`.
        let appIDs: [UUID]
        let icons: [UUID: String]
        let expires: TimeInterval
        let includesAllApps: Bool
        let includesIcons: Bool
        let includesReopenLast: Bool
        /// Mirror gallery: the list is exact windows, never an app, reopen, or installed row.
        let exactWindowsOnly: Bool
        var page: Int
        /// Nil until a device sets a filter. An empty string is an explicit clear and is echoed.
        var query: String? = nil
        var pageCount: Int { WindowPickerBroker.pageCount(for: choices.count) }
    }
    private enum Phase {
        case pending(request: UUID, asked: TimeInterval, page: Int, includesIcons: Bool,
                     includesReopenLast: Bool, includesAllApps: Bool, exactWindowsOnly: Bool)
        case ready(Offer)
        /// Remember just the expired token briefly so a delayed choose gets a terminal answer.
        case expired(offer: UUID, until: TimeInterval)
    }
    private struct Entry { let key: Data; var phase: Phase }
    private struct Handoff {
        let key: Data
        let route: String
        let source: Source
        let expires: TimeInterval
        let revealedWindow: WindowInfo?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var lastRequest: [Data: TimeInterval] = [:]
    private var lastInstalledRequest: [Data: TimeInterval] = [:]
    private var denied: [Data: (at: TimeInterval, note: String?)] = [:]
    private var picks: [Data: (id: UUID, expires: TimeInterval)] = [:]
    private var handoff: Handoff?
    /// Last host push check per session with a ready list, so a catalog sweep publishes at most
    /// about once a second per chooser. Cleared with its entry; never a pick, handoff or spacing.
    private var lastPush: [ObjectIdentifier: TimeInterval] = [:]

    package init() {}

    /// Nothing waits on a timer: no lookup, offer, pick, handoff, denial shown or spacing.
    package var isIdle: Bool {
        entries.isEmpty && handoff == nil && picks.isEmpty && denied.isEmpty
            && lastRequest.isEmpty && lastInstalledRequest.isEmpty && lastPush.isEmpty
    }

    /// A pick in flight or a handoff exists: the Mac offers Stop for it. A list alone is not a choice under way.
    package var inProgress: Bool { handoff != nil || !picks.isEmpty }

    /// The key holding the handoff, if any.
    package var handoffKey: Data? { handoff?.key }

    /// The live offer of each session with a ready list (what the server lets a list carry).
    package var liveOffers: [ObjectIdentifier: UUID] {
        entries.compactMapValues { if case .ready(let offer) = $0.phase { return offer.id }; return nil }
    }

    /// The keys holding the slot now (a pick in flight or a handoff).
    package var holders: Set<Data> {
        var keys = Set(picks.keys)
        if let handoff { keys.insert(handoff.key) }
        return keys
    }

    /// Every key with something of its own here: a lookup, a list, a pick or a handoff.
    package var keys: Set<Data> { holders.union(entries.values.map(\.key)) }

    /// Another key holds the slot.
    package func reserved(against key: Data) -> Bool { holders.contains { $0 != key } }

    package func canPreview(_ offerID: UUID, for session: ObjectIdentifier, key: Data, now: TimeInterval) -> Bool {
        guard let entry = entries[session], entry.key == key, case .ready(let offer) = entry.phase else { return false }
        return offer.id == offerID && !offer.includesAllApps && now < offer.expires
    }

    /// Resolve an exact disclosed window without consuming the Mirror gallery's offer.
    package func mirrorFocusSource(offer: String, choice: String, for session: ObjectIdentifier,
                                   key: Data, now: TimeInterval) -> Source? {
        guard WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(choice),
              let offerID = UUID(uuidString: offer), let choiceID = UUID(uuidString: choice),
              canPreview(offerID, for: session, key: key, now: now),
              let entry = entries[session], case .ready(let live) = entry.phase,
              let found = live.choices.first(where: { $0.id == choiceID }),
              found.source.isExactWindow else { return nil }
        return found.source
    }

    package func previewSources(for session: ObjectIdentifier, key: Data, offerID: UUID,
                                now: TimeInterval, perWindow: Bool = false,
                                offscreen: Bool = false) -> [(id: UUID, source: Source)] {
        guard canPreview(offerID, for: session, key: key, now: now),
              let entry = entries[session], case .ready(let offer) = entry.phase else { return [] }
        var apps: Set<UUID> = []
        let visible = offer.choices.indices.compactMap { index -> (id: UUID, source: Source)? in
            let choice = offer.choices[index]
            guard case .window = choice.source.kind,
                  perWindow || apps.insert(offer.appIDs[index]).inserted else { return nil }
            return choice
        }
        guard perWindow, offscreen else { return visible }
        return visible + offer.choices.filter { $0.source.kind == .offscreen }
            + offer.choices.filter { $0.source.kind == .minimized }
    }

    package func state(for session: ObjectIdentifier, key: Data?) -> WindowPickerState {
        guard let key else { return .init(state: .available) }
        if let entry = entries[session], entry.key == key {
            switch entry.phase {
            case .pending(_, _, _, _, _, let includesAllApps, _):
                return .init(state: .pending, catalog: includesAllApps ? WindowPickerState.installedCatalog : nil)
            case .expired: break
            case .ready(let offer):
                let visible = Self.visibleIndices(offer)
                let pageCount = Self.pageCount(for: visible.count)
                let page = min(max(0, offer.page), pageCount - 1)
                let start = page * WindowPickerState.maxChoices
                let slice = visible.dropFirst(start).prefix(WindowPickerState.maxChoices)
                var seenApps: Set<UUID> = []
                return .init(state: .ready, offer: offer.id.uuidString.lowercased(),
                             choices: slice.map { index in
                                 let choice = offer.choices[index]
                                 let appID = offer.appIDs[index]
                                 let choiceKind: String
                                 switch choice.source.kind {
                                 case .window, .minimized, .offscreen: choiceKind = WindowPickerState.Choice.windowKind
                                 case .app: choiceKind = WindowPickerState.Choice.appKind
                                 case .closedApp: choiceKind = WindowPickerState.Choice.reopenKind
                                 case .installedApp: choiceKind = WindowPickerState.Choice.installedKind
                                 }
                                 var row = WindowPickerState.Choice.bounded(
                                     id: choice.id, app: choice.source.app, title: choice.source.label,
                                     kind: choiceKind,
                                     appID: appID, detail: choice.source.detail,
                                     bundleID: choice.source.bundleID)
                                 if seenApps.insert(appID).inserted { row.iconPNG = offer.icons[appID] }
                                 return row
                             },
                             page: page, pageCount: pageCount,
                             catalog: offer.includesAllApps ? WindowPickerState.installedCatalog : nil,
                             search: 1, query: offer.query)
            }
        }
        // A pick in flight or a handoff waiting for its session is not an answer yet.
        if picks[key] != nil || handoff?.key == key { return .init(state: .available) }
        if let shown = denied[key] { return .init(state: .denied, note: shown.note.map(WindowPickerState.boundedNote)) }
        return .init(state: .available)
    }

    /// A device asks for the list. Naming its live ready offer pages that same snapshot; anything else asks for
    /// a fresh one (`lookup`), spaced and cooled down per key, and never while another key's pick is under way.
    ///
    /// `query` nil leaves that snapshot's filter unchanged. A non-nil query, including `""`, filters the same
    /// frozen choices and keeps the offer id. It does not look the catalog up again. A query that fails
    /// `WindowPickerMessage.isValidQuery`, or that does not name this session's unexpired ready offer, is
    /// ignored and does not rescan.
    ///
    /// `exactWindowsOnly` is the Mirror gallery. Pushes for that offer keep exact windows and drop app,
    /// reopen, and installed rows.
    package mutating func request(from session: ObjectIdentifier, key: Data, page: Int = 0, offer named: String? = nil,
                                  includesIcons: Bool = false, includesReopenLast: Bool = false, includesAllApps: Bool = false,
                                  exactWindowsOnly: Bool = false,
                                  query: String? = nil, now: TimeInterval) -> RequestOutcome {
        if let query, !WindowPickerMessage.isValidQuery(query) { return .ignored }
        if let entry = entries[session], entry.key != key {
            if query != nil { return .ignored }
            entries[session] = nil
            lastPush[session] = nil
        }
        if case .ready(var live) = entries[session]?.phase, let named, live.id.uuidString.lowercased() == named,
           now < live.expires {
            if let query { live.query = query }
            let pages = Self.filteredPageCount(live)
            live.page = min(max(0, page), pages - 1)
            entries[session] = Entry(key: key, phase: .ready(live))
            return .paged
        }
        if query != nil { return .ignored }
        if case .pending = entries[session]?.phase { return .ignored }
        if let last = includesAllApps ? lastInstalledRequest[key] : lastRequest[key],
           now - last < Self.requestSpacing { return .ignored }
        if let shown = denied[key], now - shown.at < Self.deniedCooldown { return .ignored }
        guard !reserved(against: key), picks[key] == nil, handoff?.key != key else { return .ignored }
        if includesAllApps {
            lastInstalledRequest[key] = now
            Self.bound(&lastInstalledRequest)
        } else {
            lastRequest[key] = now
            Self.bound(&lastRequest)
        }
        // One list per key: another session of the same key gives its offer up.
        for (other, entry) in entries where other != session && entry.key == key {
            entries[other] = nil
            lastPush[other] = nil
        }
        denied[key] = nil
        let request = UUID()
        entries[session] = Entry(key: key, phase: .pending(request: request, asked: now,
                                                           page: min(max(0, page), WindowPickerState.maxPages - 1),
                                                           includesIcons: includesIcons,
                                                           includesReopenLast: includesReopenLast,
                                                           includesAllApps: includesAllApps,
                                                           exactWindowsOnly: exactWindowsOnly))
        lastPush[session] = nil
        return .lookup(request)
    }

    /// The pending request still belongs to this session and its deadline has not passed.
    package func isLookingUp(_ request: UUID, for session: ObjectIdentifier, key: Data, now: TimeInterval) -> Bool {
        guard let entry = entries[session], entry.key == key,
              case .pending(let pending, let asked, _, _, _, _, _) = entry.phase else { return false }
        return pending == request && now - asked < Self.lookupTimeout
    }

    /// The Mac listed its choices for `request`: the session gets a fresh offer, in this fixed order, capped.
    /// Returns the session whose state changed, nil when the request is gone (Stop, lock, revocation, a newer one).
    package mutating func fill(_ request: UUID, sources: [Source], iconsByPID: [Int32: Data] = [:],
                               iconsByBundle: [String: Data] = [:],
                               closedAppIcon: Data? = nil, installedIcons: [String: Data] = [:],
                               now: TimeInterval) -> ObjectIdentifier? {
        guard let (session, entry) = entries.first(where: {
            isLookingUp(request, for: $0.key, key: $0.value.key, now: now)
        }), case .pending(_, _, let page, let includesIcons, let includesReopenLast, let includesAllApps, let exactWindowsOnly) = entry.phase else { return nil }
        let reopenLast = includesReopenLast && !exactWindowsOnly
        let allApps = includesAllApps && !exactWindowsOnly
        let catalogSources = exactWindowsOnly ? sources.filter(\.isExactWindow) : sources
        let listed = Self.listedSources(catalogSources, includesReopenLast: reopenLast, includesAllApps: allApps)
        let (appIDs, icons) = Self.makeAppIDsAndIcons(for: listed, includesIcons: includesIcons,
                                                      iconsByPID: iconsByPID, iconsByBundle: iconsByBundle,
                                                      closedAppIcon: closedAppIcon, installedIcons: installedIcons,
                                                      reusing: nil)
        var offer = Offer(id: UUID(), choices: listed.map { (id: UUID(), source: $0) }, appIDs: appIDs,
                          icons: icons, expires: now + Self.offerLifetime, includesAllApps: allApps,
                          includesIcons: includesIcons, includesReopenLast: reopenLast,
                          exactWindowsOnly: exactWindowsOnly, page: 0)
        offer.page = min(page, offer.pageCount - 1)
        entries[session] = Entry(key: entry.key, phase: .ready(offer))
        lastPush[session] = now
        return session
    }

    /// One session's catalog for a host push. `running` may be shared across sessions; a
    /// `.closedApp` row in it is ignored. `closedApp` is this session's reopen-last row only.
    /// `installed` is merged, alphabetically, only into an All Apps offer.
    package struct PushCatalog: Sendable {
        package var running: [Source]
        package var installed: [Source]
        package var closedApp: Source?
        package var iconsByPID: [Int32: Data]
        package var iconsByBundle: [String: Data]
        package var closedAppIcon: Data?
        package var installedIcons: [String: Data]

        package init(running: [Source], installed: [Source] = [], closedApp: Source? = nil,
                     iconsByPID: [Int32: Data] = [:], iconsByBundle: [String: Data] = [:],
                     closedAppIcon: Data? = nil, installedIcons: [String: Data] = [:]) {
            self.running = running
            self.installed = installed
            self.closedApp = closedApp
            self.iconsByPID = iconsByPID
            self.iconsByBundle = iconsByBundle
            self.closedAppIcon = closedAppIcon
            self.installedIcons = installedIcons
        }
    }

    /// Host push for one ready chooser, throttled to about once a second for that session.
    /// Other sessions keep their offers and their push times, so a second session can be
    /// refreshed in the same second from its own catalog.
    ///
    /// Reopen-last uses only `catalog.closedApp`. An All Apps offer is rebuilt alphabetically
    /// from this session's running rows plus its installed rows. A Mirror gallery offer keeps
    /// exact windows only. Unchanged rows keep the offer. A changed list keeps its offer id,
    /// filter, and page when that page still exists, and reuses stable choice and app ids.
    /// Pending lookups, picks, handoffs, denials and spacing are untouched.
    /// Returns whether this session's published rows changed.
    @discardableResult
    package mutating func refreshReadyOffer(for session: ObjectIdentifier, key: Data,
                                           catalog: PushCatalog, now: TimeInterval) -> Bool {
        guard let entry = entries[session], entry.key == key,
              case .ready(let offer) = entry.phase, now < offer.expires else { return false }
        if let last = lastPush[session], now - last < Self.pushSpacing { return false }
        lastPush[session] = now
        let listed = Self.pushedSources(for: offer, catalog: catalog)
        if listed == offer.choices.map(\.source) {
            boundPush()
            return false
        }
        let (appIDs, icons) = Self.makeAppIDsAndIcons(for: listed, includesIcons: offer.includesIcons,
                                                      iconsByPID: catalog.iconsByPID, iconsByBundle: catalog.iconsByBundle,
                                                      closedAppIcon: catalog.closedAppIcon, installedIcons: catalog.installedIcons,
                                                      reusing: offer)
        let next = Offer(id: offer.id, choices: Self.reusedChoiceIDs(for: listed, reusing: offer),
                         appIDs: appIDs, icons: icons, expires: now + Self.offerLifetime,
                         includesAllApps: offer.includesAllApps, includesIcons: offer.includesIcons,
                         includesReopenLast: offer.includesReopenLast, exactWindowsOnly: offer.exactWindowsOnly,
                         page: min(offer.page, max(0, Self.pageCount(for: listed.count) - 1)),
                         query: offer.query)
        entries[session] = Entry(key: entry.key, phase: .ready(next))
        boundPush()
        return true
    }

    /// Rows this offer publishes from this session's catalog. A closed-app row carried in
    /// `running` is dropped so one pairing's last app cannot ride into another pairing.
    private static func pushedSources(for offer: Offer, catalog: PushCatalog) -> [Source] {
        let withoutClosed = catalog.running.filter { source in
            if case .closedApp = source.kind { return false }
            return true
        }
        if offer.exactWindowsOnly {
            return listedSources(withoutClosed.filter(\.isExactWindow),
                                 includesReopenLast: false, includesAllApps: false)
        }
        if offer.includesAllApps {
            let running = withoutClosed.filter { source in
                if case .installedApp = source.kind { return false }
                return true
            }
            let carried = withoutClosed.filter { source in
                if case .installedApp = source.kind { return true }
                return false
            }
            let merged = WindowPickerCatalog.withInstalledApps(running: running,
                                                               installed: catalog.installed + carried)
            return listedSources(merged, includesReopenLast: false, includesAllApps: true)
        }
        var running = withoutClosed
        if offer.includesReopenLast, let closed = catalog.closedApp, case .closedApp = closed.kind {
            running.append(closed)
        }
        return listedSources(running, includesReopenLast: offer.includesReopenLast, includesAllApps: false)
    }

    private static func listedSources(_ sources: [Source], includesReopenLast: Bool,
                                      includesAllApps: Bool) -> [Source] {
        let running = sources.filter { !$0.isClosedApp }
        let runningBundles = Set(running.map(\.bundleID).filter { !$0.isEmpty })
        let normalized: [Source]
        if includesAllApps {
            var bundles = runningBundles
            normalized = sources.filter { source in
                switch source.kind {
                case .closedApp: return false
                case .installedApp: return !source.bundleID.isEmpty && bundles.insert(source.bundleID).inserted
                case .window, .minimized, .offscreen, .app: return true
                }
            }
        } else {
            let closedCandidate = includesReopenLast ? sources.first(where: { source in
                guard case .closedApp = source.kind else { return false }
                return !source.bundleID.isEmpty && !runningBundles.contains(source.bundleID)
            }) : nil
            normalized = (closedCandidate.map { [$0] } ?? []) + running
        }
        return Array(normalized.prefix(Self.maxListed))
    }

    private static func makeAppIDsAndIcons(for listed: [Source], includesIcons: Bool,
                                           iconsByPID: [Int32: Data], iconsByBundle: [String: Data],
                                           closedAppIcon: Data?, installedIcons: [String: Data],
                                           reusing old: Offer?) -> ([UUID], [UUID: String]) {
        var oldReps: [(source: Source, id: UUID)] = []
        if let old {
            for (index, appID) in old.appIDs.enumerated() {
                guard index < old.choices.count else { continue }
                if !oldReps.contains(where: { $0.id == appID }) {
                    oldReps.append((old.choices[index].source, appID))
                }
            }
        }
        var instances: [(source: Source, id: UUID)] = []
        var appIDs: [UUID] = []
        appIDs.reserveCapacity(listed.count)
        for source in listed {
            if let known = instances.first(where: { $0.source.sameInstance(source) }) {
                appIDs.append(known.id)
            } else if let old = oldReps.first(where: { $0.source.sameInstance(source) }),
                      !instances.contains(where: { $0.id == old.id }) {
                instances.append((source, old.id))
                appIDs.append(old.id)
            } else {
                let id = UUID()
                instances.append((source, id))
                appIDs.append(id)
            }
        }
        var icons: [UUID: String] = [:]
        if includesIcons {
            for instance in instances {
                let png: Data?
                switch instance.source.kind {
                case .closedApp: png = closedAppIcon
                case .installedApp: png = installedIcons[instance.source.bundleID]
                case .window, .minimized, .offscreen, .app:
                    switch Self.iconKey(for: instance.source) {
                    case .pid(let pid): png = iconsByPID[pid]
                    case .bundle(let id): png = iconsByBundle[id]
                    case nil: png = nil
                    }
                }
                if let png, let icon = WindowPickerIcon.encode(png) {
                    icons[instance.id] = icon
                } else if let old, let kept = old.icons[instance.id] {
                    icons[instance.id] = kept
                }
            }
        } else if let old {
            icons = old.icons
        }
        return (appIDs, icons)
    }

    private static func reusedChoiceIDs(for listed: [Source], reusing old: Offer) -> [(id: UUID, source: Source)] {
        var used: Set<UUID> = []
        return listed.map { source in
            if let match = old.choices.first(where: { $0.source == source && !used.contains($0.id) }) {
                used.insert(match.id)
                return (id: match.id, source: source)
            }
            return (id: UUID(), source: source)
        }
    }

    private mutating func boundPush() {
        lastPush = lastPush.filter { entries[$0.key] != nil }
        guard lastPush.count > Self.maxKeys else { return }
        for (session, _) in lastPush.sorted(by: { $0.value < $1.value }).prefix(lastPush.count - Self.maxKeys) {
            lastPush[session] = nil
        }
    }

    /// A choose consumes the session's offer whatever comes of it. Only a fresh, matching one grants, and
    /// reserves the slot for the key under a new ticket; any other ends in `denied`.
    package mutating func choose(offer: String, id: String, from session: ObjectIdentifier, key: Data,
                                 now: TimeInterval) -> ChooseOutcome {
        guard let entry = entries[session], entry.key == key, !reserved(against: key), picks[key] == nil,
              handoff?.key != key else { return .ignored }
        let expiredNote = "The app list expired. Open Choose App and try again."
        let current: Offer
        switch entry.phase {
        case .pending: return .ignored
        case .expired(let old, let until):
            guard now < until, old.uuidString.lowercased() == offer else { return .ignored }
            entries[session] = nil
            lastPush[session] = nil
            deny(key, note: expiredNote, now: now)
            return .refused
        case .ready(let live): current = live
        }
        entries[session] = nil
        lastPush[session] = nil
        guard now < current.expires, current.id.uuidString.lowercased() == offer,
              let pick = current.choices.first(where: { $0.id.uuidString.lowercased() == id }),
              Self.matches(pick.source, query: current.query) else {
            deny(key, note: now >= current.expires ? expiredNote : nil, now: now)
            return .refused
        }
        let ticket = Ticket(id: UUID(), key: key)
        picks[key] = (ticket.id, now + Self.pickLifetime)
        return .grant(pick.source, ticket)
    }

    /// A tap on an app in the Mac's Dock in App Windows (kind 218): the Mac resolved its own verified Dock entry to
    /// `source` just now, so no picker offer is named. Like a choose, it gives up the session's list and reserves the
    /// slot for the key under a new ticket, on the same terms: never while another key holds it, a pick of this key
    /// is in flight, or this key has a handoff.
    package mutating func grantDock(_ source: Source, from session: ObjectIdentifier, key: Data,
                                    now: TimeInterval) -> Ticket? {
        guard !reserved(against: key), picks[key] == nil, handoff?.key != key else { return nil }
        if entries[session]?.key == key { entries[session] = nil; lastPush[session] = nil }
        let ticket = Ticket(id: UUID(), key: key)
        picks[key] = (ticket.id, now + Self.pickLifetime)
        return ticket
    }

    /// An automatic follow defers to a chooser. A new explicit sibling pick or a close fallback
    /// can consume its own unused offer. An accepted pick still holds the slot.
    package mutating func beginFollow(from session: ObjectIdentifier, key: Data, now: TimeInterval,
                                      supersedingOffer: Bool = false) -> Ticket? {
        if !supersedingOffer, let entry = entries[session] {
            switch entry.phase {
            case .pending(_, let asked, _, _, _, _, _) where now - asked < Self.lookupTimeout: return nil
            case .ready(let offer) where now < offer.expires: return nil
            default: break
            }
        }
        guard !reserved(against: key), picks[key] == nil, handoff == nil else { return nil }
        if supersedingOffer { entries[session] = nil; lastPush[session] = nil }
        let ticket = Ticket(id: UUID(), key: key)
        picks[key] = (ticket.id, now + Self.pickLifetime)
        return ticket
    }

    /// The ticket is still its key's pick in flight.
    package func isCurrent(_ ticket: Ticket) -> Bool { picks[ticket.key]?.id == ticket.id }

    /// Check the deadline at dispatch as well as on the periodic expiry tick.
    package func canPublish(_ ticket: Ticket, now: TimeInterval) -> Bool {
        now < (deadline(for: ticket) ?? -.infinity)
    }

    package func deadline(for ticket: Ticket) -> TimeInterval? {
        guard let pick = picks[ticket.key], pick.id == ticket.id else { return nil }
        return pick.expires
    }

    /// The grant was published: the slot is free.
    package mutating func finish(_ ticket: Ticket) {
        if isCurrent(ticket) { picks[ticket.key] = nil }
    }

    /// The grant failed: `denied` for the key (with `note`, the reason the device may show), if this was still
    /// its pick. True when it was.
    @discardableResult
    package mutating func fail(_ ticket: Ticket, note: String? = nil, now: TimeInterval) -> Bool {
        guard let pick = picks[ticket.key], pick.id == ticket.id else { return false }
        picks[ticket.key] = nil
        deny(ticket.key, note: now >= pick.expires ? Self.timeoutNote : note, now: now)
        return true
    }

    /// The live recipient changes window: the pick in flight becomes the key's one handoff of exactly `source`
    /// (a concrete window, already revealed), claimable by that key over the same route. False if the ticket
    /// was voided meanwhile.
    @discardableResult
    package mutating func hold(_ ticket: Ticket, source: Source, route: String, now: TimeInterval,
                               revealedWindow: WindowInfo? = nil) -> Bool {
        guard !source.isClosedApp,
              let pick = picks[ticket.key], pick.id == ticket.id, now < pick.expires else { return false }
        if let revealedWindow {
            guard source.kind == .window, source.windowID == revealedWindow.id,
                  source.title == revealedWindow.title, source.bundleID == revealedWindow.bundleID else { return false }
        }
        picks[ticket.key] = nil
        handoff = Handoff(key: ticket.key, route: route, source: source, expires: min(pick.expires, now + Self.handoffLifetime),
                          revealedWindow: revealedWindow)
        return true
    }

    /// A new session of the handoff's key takes it once, as a new pick in flight. Another route voids it
    /// (`denied`); a lapsed one is gone.
    package mutating func takeHandoff(for key: Data?, route: String, now: TimeInterval)
        -> (source: Source, ticket: Ticket, revealedWindow: WindowInfo?)? {
        guard let key, let held = handoff, held.key == key else { return nil }
        handoff = nil
        guard now < held.expires else { deny(key, note: Self.timeoutNote, now: now); return nil }
        guard held.route == route else { deny(key, now: now); return nil }
        let ticket = Ticket(id: UUID(), key: key)
        picks[key] = (ticket.id, held.expires)
        return (held.source, ticket, held.revealedWindow)
    }

    /// The key was cut off (its pairing removed, its route disabled or revoked): nothing of it survives,
    /// with or without a session.
    package mutating func revoke(key: Data) {
        for (session, entry) in entries where entry.key == key {
            entries[session] = nil
            lastPush[session] = nil
        }
        picks[key] = nil
        if handoff?.key == key { handoff = nil }
    }

    /// Timeouts: a lookup that hung, a stale offer, pick and handoff lapse, a denial stops showing, spacing
    /// ends. Returns whether anything a list shows changed.
    package mutating func expire(now: TimeInterval) -> Bool {
        var changed = false
        for (session, entry) in entries {
            switch entry.phase {
            case .pending(_, let asked, _, _, _, _, _) where now - asked >= Self.lookupTimeout:
                entries[session] = nil
                changed = true
            case .ready(let offer) where now >= offer.expires:
                entries[session] = Entry(key: entry.key, phase: .expired(offer: offer.id, until: offer.expires + Self.deniedShown))
                changed = true
            case .expired(_, let until) where now >= until:
                entries[session] = nil
            default: break
            }
        }
        for (key, pick) in picks where now >= pick.expires {
            picks[key] = nil
            deny(key, note: Self.timeoutNote, now: now)
            changed = true
        }
        if let held = handoff, now >= held.expires {
            handoff = nil
            deny(held.key, note: Self.timeoutNote, now: now)
            changed = true
        }
        let shown = denied.count
        denied = denied.filter { now - $0.value.at < Self.deniedShown }
        if denied.count != shown { changed = true }
        lastRequest = lastRequest.filter { now - $0.value < Self.requestSpacing }
        lastInstalledRequest = lastInstalledRequest.filter { now - $0.value < Self.requestSpacing }
        lastPush = lastPush.filter { session, _ in
            guard let entry = entries[session], case .ready(let offer) = entry.phase else { return false }
            return now < offer.expires
        }
        return changed
    }

    /// A session left or was revoked. What follows the key (spacing, a denial, a pick in flight, a handoff)
    /// stays with the key.
    package mutating func forget(_ session: ObjectIdentifier) {
        entries[session] = nil
        lastPush[session] = nil
    }

    /// Lock, sleep, Stop at the Mac, a manual grant, quit: nothing looked up, offered, in flight or held
    /// survives, and nothing resumes until a device asks again. A key whose pick or handoff this voids gets
    /// `denied`.
    package mutating func cancelAll(now: TimeInterval) {
        for key in picks.keys { deny(key, now: now) }
        if let held = handoff { deny(held.key, now: now) }
        entries = [:]
        picks = [:]
        handoff = nil
        lastPush = [:]
    }

    private static func pageCount(for count: Int) -> Int {
        max(1, (count + WindowPickerState.maxChoices - 1) / WindowPickerState.maxChoices)
    }

    private static func filteredPageCount(_ offer: Offer) -> Int {
        pageCount(for: offer.choices.lazy.filter { matches($0.source, query: offer.query) }.count)
    }

    /// Indexes into the frozen snapshot, in offer order, after the current app/window-title filter.
    private static func visibleIndices(_ offer: Offer) -> [Int] {
        offer.choices.indices.filter { matches(offer.choices[$0].source, query: offer.query) }
    }

    /// Case- and diacritic-insensitive. An empty or absent query keeps every choice eligible.
    private static func matches(_ source: Source, query: String?) -> Bool {
        guard let query, !query.isEmpty else { return true }
        return source.app.localizedStandardContains(query)
            || source.title.localizedStandardContains(query)
            || source.label.localizedStandardContains(query)
    }

    private mutating func deny(_ key: Data, note: String? = nil, now: TimeInterval) {
        denied[key] = (now, note)
        if denied.count > Self.maxKeys {
            for (old, _) in denied.sorted(by: { $0.value.at < $1.value.at }).prefix(denied.count - Self.maxKeys) {
                denied[old] = nil
            }
        }
    }

    private static func bound(_ table: inout [Data: TimeInterval]) {
        guard table.count > Self.maxKeys else { return }
        for (key, _) in table.sorted(by: { $0.value < $1.value }).prefix(table.count - Self.maxKeys) { table[key] = nil }
    }
}

/// One look at the window a device already chose. It names that window id only: another window of the
/// same app is not a candidate, and the app's name is not an identity.
package struct ExactWindowFacts: Equatable, Sendable {
    package var locked: Bool
    package var routeCurrent: Bool
    package var captureAllowed: Bool
    package var ownerTerminated: Bool
    package var ownerHidden: Bool
    package var launchMatches: Bool
    /// Same id, process, required title (if any), and catalog eligibility, on screen.
    package var exactOnScreen: Bool
    /// That same identity is in this snapshot but not on screen.
    package var exactOffScreen: Bool
    /// This window id still belongs to the process, and its title is no longer the disclosed one.
    package var retitled: Bool
    /// This window id now belongs to a different process.
    package var replaced: Bool
    /// Window-server bounds exist and are equal to the capture frame. Any difference is unsettled
    /// geometry, not a rounding allowance.
    package var boundsMatch: Bool

    mutating func observe(windowID: UInt32, pid: Int32, title: String, onScreen: Bool,
                          pickedID: UInt32, pickedPID: Int32, requiredTitle: String?,
                          listed: @autoclosure () -> Bool, liveBoundsMatch: @autoclosure () -> Bool) {
        guard windowID == pickedID else { return }
        replaced = pid != pickedPID
        guard !replaced else { return }
        retitled = requiredTitle.map { title != $0 } ?? false
        guard !retitled, listed() else { return }
        exactOnScreen = onScreen
        exactOffScreen = !onScreen
        boundsMatch = onScreen && liveBoundsMatch()
    }
}

/// What a pick may do with the exact window. Lock, a lost route, and a capture refusal are not claims
/// that the window is gone. A transient miss retries that same window. A missing, moved, or retitled
/// window is refused and is not replaced.
package enum ExactWindowGrant {
    /// ScreenCaptureKit's frame can lag the window server by about two seconds. Same-id re-reads stay
    /// inside this budget. The lookup itself is limited to the monotonic time still remaining.
    package static let settleBudget: TimeInterval = 2
    package static let retryPause: TimeInterval = 0.2
    /// Stops the re-read if the monotonic clock does not advance.
    package static let maxLooks: Int = 8
    package static let staleNote = "That window is no longer available to share."

    static func requiredTitle(_ disclosed: String, windowID: UInt32, restoring originalID: UInt32?) -> String? {
        windowID == originalID ? nil : disclosed
    }

    /// Fixed classification for a finished pick. The word is the whole log line; it carries no title,
    /// process, token, or geometry.
    package enum Reason: String, Equatable, Sendable {
        case lock, route, access, vanished, retitled, bounds
    }

    package enum Decision: Equatable, Sendable {
        case grant
        case retrySame
        case refuse(Reason)
    }

    package static func decide(_ facts: ExactWindowFacts, lastAttempt: Bool) -> Decision {
        if facts.locked { return .refuse(.lock) }
        if !facts.routeCurrent { return .refuse(.route) }
        if !facts.captureAllowed { return .refuse(.access) }
        if facts.retitled { return .refuse(.retitled) }
        if facts.replaced || facts.ownerTerminated || !facts.launchMatches { return .refuse(.vanished) }
        if facts.exactOnScreen && !facts.ownerHidden && facts.boundsMatch { return .grant }
        if lastAttempt { return .refuse(facts.exactOnScreen && !facts.ownerHidden ? .bounds : .vanished) }
        return .retrySame
    }
}

/// A replacement leaves the current grant intact until the last preparation check.
struct ScopedGrantPreflight {
    let replacing: Bool

    func report(_ note: String?, publish: (String?) -> Void) {
        if !replacing { publish(note) }
    }

    func commit(if ready: Bool, retire: () -> Void) -> Bool {
        guard ready else { return false }
        retire()
        return true
    }
}

/// Who is offered device-side choice at all (pure, so the check drives it): a paired, pinned session of an
/// unlocked one-window Mac running Sill.app's policy, not revoked, while no other device's share is live, no
/// manual grant is under way and no other key has a pick or handoff. An unknown, unpaired, revoked or locked
/// session gets no picker, so no request of its is ever answered with a list.
package enum WindowPickerGate {
    package static func offers(scopedMode: Bool, policy: Bool, unlocked: Bool, shuttingDown: Bool, revoked: Bool,
                               key: Data?, paired: Bool, otherRecipientLive: Bool, manualGrant: Bool,
                               reservedByOther: Bool) -> Bool {
        scopedMode && policy && unlocked && !shuttingDown && !revoked && key != nil && paired && !otherRecipientLive
            && !manualGrant && !reservedByOther
    }

    /// Whether a device's hello is refused because another device already holds the Mac's one window
    /// share, or the pick that starts it: the second would be offered nothing and left to hang up
    /// with no reason, so it is told why instead. A Terminal consent link is independent of the
    /// window slot, and a Mirror owner is not a window share: the second device is still offered
    /// Mirror, and the same-device handover runs as usual. Pure, so the check drives it.
    package static func refusesHello(singleWindow: Bool, terminalConsent: Bool,
                                     ownerElsewhere: Bool, ownerIsMirror: Bool, shareElsewhere: Bool) -> Bool {
        singleWindow && !terminalConsent && (shareElsewhere || (ownerElsewhere && !ownerIsMirror))
    }
}

/// The order and labels of an offer's choices (pure, so the check drives it): app instances grouped, those
/// with a window on screen first, then those with only minimized windows, then app-only choices; by name,
/// then launch. Two instances sharing a name are "Name (2)"; a title repeated within one
/// instance is "Title · 2". Windows keep the given order within their instance, on screen before minimized.
package enum WindowPickerCatalog {
    /// Keep the running instance and its exact windows when it also has an installed entry.
    static func withInstalledApps(running: [WindowPickerBroker.Source],
                                  installed: [WindowPickerBroker.Source]) -> [WindowPickerBroker.Source] {
        var bundleIDs = Set(running.map(\.bundleID))
        let additional = installed.filter { bundleIDs.insert($0.bundleID).inserted }
        return (running + additional).sorted { a, b in
            a.app.localizedStandardCompare(b.app) == .orderedAscending
        }
    }

    package static func arrange(_ sources: [WindowPickerBroker.Source],
                                preferredBundleID: String? = nil) -> [WindowPickerBroker.Source] {
        struct Group { var sources: [WindowPickerBroker.Source]; let first: Int; var rank = 0 }
        var groups: [Group] = []
        for (index, source) in sources.enumerated() {
            if let at = groups.firstIndex(where: { $0.sources[0].sameInstance(source) }) {
                groups[at].sources.append(source)
            } else {
                groups.append(Group(sources: [source], first: index))
            }
        }
        let preferred = preferredBundleID.flatMap { $0.isEmpty ? nil : $0 }
        func rank(_ group: Group) -> Int {
            if group.sources.contains(where: \.isClosedApp) { return -2 }
            if let preferred, group.sources.contains(where: { $0.bundleID == preferred }) { return -1 }
            if group.sources.contains(where: { $0.kind == .window }) { return 0 }
            if group.sources.contains(where: { $0.kind == .minimized || $0.kind == .offscreen }) { return 1 }
            return 2
        }
        for index in groups.indices { groups[index].rank = rank(groups[index]) }
        groups.sort {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            let order = $0.sources[0].app.localizedStandardCompare($1.sources[0].app)
            if order != .orderedSame { return order == .orderedAscending }
            let (launch0, launch1) = ($0.sources[0].launched.dateForSorting, $1.sources[0].launched.dateForSorting)
            if launch0 != launch1 { return launch0 < launch1 }
            return $0.first < $1.first
        }
        var seenNames: [String: Int] = [:]
        var out: [WindowPickerBroker.Source] = []
        for group in groups {
            let name = group.sources[0].app
            let count: Int
            if group.sources[0].isClosedApp {
                count = 1
            } else {
                count = (seenNames[name] ?? 0) + 1
                seenNames[name] = count
            }
            let app = count == 1 ? name : "\(name) (\(count))"
            let ordered = group.sources.filter { $0.kind == .window } + group.sources.filter { $0.kind == .minimized }
                + group.sources.filter { $0.kind == .offscreen }
                + group.sources.filter { if case .app = $0.kind { return true }; return false }
                + group.sources.filter(\.isClosedApp)
            var seenTitles: [String: Int] = [:]
            for source in ordered {
                let base = WindowPickerBroker.Source.defaultLabel(kind: source.kind, title: source.title)
                let n = (seenTitles[base] ?? 0) + 1
                seenTitles[base] = n
                out.append(.init(windowID: source.windowID, pid: source.pid, launched: source.launched, app: app,
                                 title: source.title, bundleID: source.bundleID, kind: source.kind,
                                 label: n == 1 ? base : "\(base) · \(n)",
                                 ownerBundleID: source.ownerBundleID))
            }
        }
        return out
    }
}
