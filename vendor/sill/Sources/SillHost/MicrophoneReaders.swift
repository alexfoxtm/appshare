import Foundation

/// Which processes reading AppShare Microphone may hear a device's voice, and so count as demand
/// (docs/microphone-plan.md; mic/README.md). The driver lists the processes with input running (pid and bundle,
/// as coreaudiod knows them) to the signed host only, and plays the feed to the pids the host names here and
/// to nobody else. Pure: the process facts come through `MicrophoneProcessFacts`, so a check can fake them.
///
/// A scoped share binds demand to its granted app. A reader counts when it is that app's own process, or when
/// it is a helper the app provably owns: its executable inside the app's bundle, signed by the same team as the
/// app, and a descendant of the app's process (Chromium and Electron apps record in an audio helper). Anything
/// less (a bundle ID that merely matches, a helper of another team, an unsigned helper) is refused, and so is
/// every reader while nothing is bound. No other process on the Mac is looked at.
enum MicrophoneReaders {
    struct Reader: Equatable, Hashable, Sendable {
        let pid: Int32
        let bundle: String
    }

    /// The granted app, as the scoped share saw it at the grant.
    struct App: Equatable, Sendable {
        let pid: Int32
        let bundleID: String?
        let bundlePath: String
    }

    enum Binding: Equatable, Sendable {
        /// Nothing granted: no reader hears anything, and there is no demand.
        case none
        /// The whole-host mode (no scoped share): any reader, as before scoped sharing. Never used for a share.
        case anyReader
        case app(App)
    }

    /// How far up the parent chain a helper may be from the app (the browser, its zygote, the helper).
    static let maxAncestry = 6

    /// `writer` is the host's own pid, the process that writes the feed: it is never an allowed
    /// reader, or the pass-through capture could hear what it wrote and feed the microphone itself.
    static func authorized(_ readers: [Reader], binding: Binding, facts: MicrophoneProcessFacts,
                           writer: Int32 = 0) -> [Int32] {
        let readers = readers.filter { $0.pid > 0 && $0.pid != writer }
        switch binding {
        case .none:
            return []
        case .anyReader:
            return Array(Set(readers.map(\.pid))).sorted()
        case .app(let app):
            return Array(Set(readers.filter { belongs($0.pid, to: app, facts: facts) }.map(\.pid))).sorted()
        }
    }

    static func belongs(_ pid: Int32, to app: App, facts: MicrophoneProcessFacts) -> Bool {
        guard pid > 0, app.pid > 0 else { return false }
        if pid == app.pid { return facts.isAlive(pid) }
        guard let root = canonicalBundle(app.bundlePath),
              let path = facts.executablePath(pid), let exe = canonical(path),
              exe.hasPrefix(root + "/"),
              let team = facts.teamID(pid), !team.isEmpty,
              let appTeam = facts.teamID(app.pid), appTeam == team else { return false }
        var current = pid
        for _ in 0..<maxAncestry {
            guard let parent = facts.parent(current), parent > 1, parent != current else { return false }
            if parent == app.pid { return true }
            current = parent
        }
        return false
    }

    private static func canonicalBundle(_ path: String) -> String? {
        guard let c = canonical(path), c.hasSuffix(".app"), c != "/" else { return nil }
        return c
    }

    private static func canonical(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
    }

    /// The driver's 'slmr' list: [{"pid": Int, "bundle": String}]; anything malformed is skipped.
    static func parse(_ plist: Any?) -> [Reader] {
        guard let list = plist as? [Any] else { return [] }
        return list.prefix(64).compactMap { item in
            guard let d = item as? [String: Any], let pid = (d["pid"] as? NSNumber)?.int32Value, pid > 0 else { return nil }
            return Reader(pid: pid, bundle: d["bundle"] as? String ?? "")
        }
    }
}

/// What the phone's session mic button may do, from its pairing's saved microphone grant
/// (`MicrophoneGrant.Trust`): only a saved grant takes the Mac's input. A pairing with no grant is
/// answered with `microphone.needs-trust` and changes nothing else, so no reader is admitted and no
/// default switched. Pure: the coordinator reads the grant and applies the decision.
enum PhoneMicrophoneTrust {
    enum Decision: Equatable, Sendable {
        /// A saved grant: the button may arm the session.
        case arm
        /// Paired, no grant yet: ask the person once, and do not take the input.
        case needsTrust
        /// The key is not on this Mac's trust list: nothing to grant.
        case notPaired
    }

    /// Pairing decides (#488): a paired device arms, and nothing else does. The stored
    /// per-device grant no longer takes part.
    static func decide(paired: Bool) -> Decision {
        guard paired else { return .notPaired }
        return .arm
    }
}

/// The two owners of one microphone binding and one default-input route: a scoped share and the
/// phone's session mic button (design v2.1). The coordinator applies it, so neither owner can end
/// what the other still holds:
/// - the button's binding wins while it is armed; disarming returns to the share's own binding, or `.none`;
/// - the route is begun by the first owner and ended by the last, never by either one alone.
struct MicrophoneOwnership: Equatable, Sendable {
    /// What the scoped share asked its readers to be, kept while the button is armed.
    private(set) var shareBinding: MicrophoneReaders.Binding = .none
    private(set) var shareRoute = false
    private(set) var sessionArmed = false

    /// What the driver's allow list is judged by now.
    var binding: MicrophoneReaders.Binding { sessionArmed ? .anyReader : shareBinding }
    /// Whether some owner still holds the default-input route.
    var routeHeld: Bool { shareRoute || sessionArmed }

    /// The share's readers changed (a share began, ended or moved): never the button's binding.
    mutating func bindShare(_ binding: MicrophoneReaders.Binding) { shareBinding = binding }

    /// The share's route owner arrived: true when it now holds the route and must begin it.
    mutating func beginShareRoute() -> Bool {
        let wasHeld = routeHeld
        shareRoute = true
        return !wasHeld
    }

    /// The share's route owner left: true when that was the last owner and the route ends.
    mutating func endShareRoute() -> Bool {
        shareRoute = false
        return !routeHeld
    }

    /// The phone's button came on: true when it now holds the route and must begin it.
    mutating func armSession() -> Bool {
        let wasHeld = routeHeld
        sessionArmed = true
        return !wasHeld
    }

    /// The phone's button went off: true when that was the last owner and the route ends.
    mutating func disarmSession() -> Bool {
        sessionArmed = false
        return !routeHeld
    }

    /// A begin that failed leaves no owner behind.
    mutating func cancelShareRoute() { shareRoute = false }
    mutating func cancelSession() { sessionArmed = false }
}

/// What the binding asks of the system about a reader. The real one reads the kernel and code signing
/// (`SystemProcessFacts`); a check fakes it.
protocol MicrophoneProcessFacts {
    func isAlive(_ pid: Int32) -> Bool
    func parent(_ pid: Int32) -> Int32?
    func executablePath(_ pid: Int32) -> String?
    /// The team identifier of the running code, only when its signature is valid; nil for ad hoc or unsigned.
    func teamID(_ pid: Int32) -> String?
}
