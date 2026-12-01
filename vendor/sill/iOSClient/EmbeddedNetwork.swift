import AppShareNetwork
import Combine
import Foundation
import Network
import StreamProtocol
import UIKit

/// Process-wide because the native library owns one app-private node.
final class EmbeddedNetwork: ObservableObject {
    static let shared = EmbeddedNetwork()
    private static let enabledKey = "AppShare.embeddedNetworkEnabled"
    private static let preferredPeerKey = "AppShare.preferredEmbeddedPeer"
    private static let automaticSuppressionKey = "AppShare.embeddedAutomaticConnectionSuppressed"
    private static let queue = DispatchQueue(label: "dev.appshare.embedded-network", qos: .userInitiated)

    struct Peer: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let online: Bool
        let displayName: String?

        var label: String {
            let value = SafeText.label(displayName ?? name)
            return value.isEmpty ? "Mac" : value
        }
    }

    enum State: String, Decodable {
        case stopped, starting, needsLogin, needsApproval, running, error

        var title: String {
            switch self {
            case .stopped, .needsLogin: return "Signed out"
            case .starting: return "Connecting to Tailscale…"
            case .needsApproval: return "Waiting for approval in Tailscale"
            case .running: return "Connected"
            case .error: return "Tailscale is unavailable"
            }
        }
    }

    struct Snapshot: Equatable {
        var state: State = .stopped
        var peers: [Peer] = []
        var name: String?
        var account: String?
        var tailnet: String?
    }

    private struct Reply: Decodable {
        var ok = false
        var state: State?
        var peers: [Peer]?
        var name: String?
        var account: String?
        var tailnet: String?
        var authURL: URL?
        var port: UInt16?
        var handle: String?
        var token: String?
        var warning: String?
    }

    final class Bridge {
        let port: UInt16
        let token: Data
        private let handle: String
        private let lock = NSLock()
        private var closed = false

        init(port: UInt16, handle: String, token: Data) {
            self.port = port
            self.handle = handle
            self.token = token
        }

        func close() {
            let shouldClose = lock.withLock {
                guard !closed else { return false }
                closed = true
                return true
            }
            guard shouldClose else { return }
            let handle = self.handle
            EmbeddedNetwork.queue.async { _ = EmbeddedNetwork.call(["op": "close", "handle": handle]) }
        }

        // An unused result arriving after cancellation still closes its bridge.
        deinit { close() }
    }

    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var authorizing = false
    @Published private(set) var enabled = false
    @Published private(set) var disconnectRevision = 0
    @Published private(set) var closing = false
    @Published private(set) var signOutWarning = false
    @Published private(set) var signOutFailed = false
    @Published private(set) var onLocalWiFi = true
    private var generation = 0
    private var poll: DispatchWorkItem?
    private var deferredStart: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private var polling = false
    private var openLogin: ((URL) -> Void)?
    private var openedLogin = false
    private var requestedLogin = false
    private var automaticSelectionConsumed = false

    var hasSavedAccount: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    var preferredPeer: String? { UserDefaults.standard.string(forKey: Self.preferredPeerKey) }

    private init() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            DispatchQueue.main.async {
                guard let self else { return }
                let wasWiFi = self.onLocalWiFi
                self.onLocalWiFi = wifi
                if wasWiFi && !wifi && !self.enabled && !self.closing && self.hasSavedAccount {
                    self.cancelDeferredStart()
                    self.start()
                }
            }
        }
        monitor.start(queue: Self.queue)
        self.pathMonitor = monitor
    }

    func takeAutomaticSelection() -> Bool {
        guard !automaticSelectionConsumed, !UserDefaults.standard.bool(forKey: Self.automaticSuppressionKey),
              snapshot.state == .running else { return false }
        automaticSelectionConsumed = true
        return true
    }

    func prefer(_ peerID: String) {
        automaticSelectionConsumed = true
        UserDefaults.standard.set(peerID, forKey: Self.preferredPeerKey)
        UserDefaults.standard.removeObject(forKey: Self.automaticSuppressionKey)
    }

    func suppressAutomaticSelection() {
        automaticSelectionConsumed = true
        UserDefaults.standard.set(true, forKey: Self.automaticSuppressionKey)
    }

    func skipAutomaticSelection() { automaticSelectionConsumed = true }

    // MARK: Main queue

    func cancelDeferredStart() {
        deferredStart?.cancel()
        deferredStart = nil
    }

    func foreground() {
        foregroundIfNeeded(hasDirectMac: { false }, forceNow: true)
    }

    /// Keeps Tailscale in standby on Wi-Fi so direct LAN discovery runs first. If no direct Wi-Fi
    /// Mac is detected within 3.5 s (or the device is on cellular/5G, or resuming a Tailscale
    /// session), starts Tailscale automatically.
    func foregroundIfNeeded(hasDirectMac: @escaping () -> Bool, forceNow: Bool = false) {
        cancelDeferredStart()
        guard !closing else { return }
        if Self.logoutPending {
            signOut()
            return
        }
        if enabled {
            if openedLogin { clearAuthorization() }
            // Poll immediately when returning from the browser. An in-flight poll already refreshes.
            if poll != nil {
                poll?.cancel()
                poll = nil
                refresh(generation: generation)
            }
        } else if hasSavedAccount {
            if forceNow || !onLocalWiFi {
                start()
            } else if !hasDirectMac() {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.closing, !self.enabled, self.hasSavedAccount else { return }
                    self.deferredStart = nil
                    if !hasDirectMac() { self.start() }
                }
                deferredStart = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
            }
        }
    }

    func connectStandby() {
        cancelDeferredStart()
        guard !closing, !authorizing, !signOutFailed, !Self.logoutPending else { return }
        automaticSelectionConsumed = false
        UserDefaults.standard.removeObject(forKey: Self.automaticSuppressionKey)
        if !enabled || snapshot.state == .error {
            start(restart: enabled)
        }
    }

    func signIn(open: @escaping (URL) -> Void) {
        guard !closing, !authorizing, !signOutFailed, !Self.logoutPending else { return }
        if !enabled || snapshot.state == .error {
            start(open: open, restart: enabled)
            return
        }
        beginAuthorization(open)
        if snapshot.state == .needsLogin {
            requestLogin(generation: generation)
        }
    }

    func stop() { deactivate(operation: "stop") }

    func signOut() { deactivate(operation: "logout") }

    private func deactivate(operation: String) {
        guard !closing else { return }
        let loggingOut = operation == "logout"
        // Commit intent before touching the native profile. This marker lives outside the engine's
        // account directory, so it survives a process termination partway through native cleanup.
        let logoutDirectory = loggingOut ? try? Self.prepareLogout() : nil
        closing = true
        signOutWarning = false
        signOutFailed = false
        generation += 1
        disconnectRevision += 1
        let generation = self.generation
        poll?.cancel()
        poll = nil
        polling = false
        clearAuthorization()
        enabled = false
        snapshot = Snapshot()
        if loggingOut {
            UserDefaults.standard.removeObject(forKey: Self.enabledKey)
            UserDefaults.standard.removeObject(forKey: Self.preferredPeerKey)
            suppressAutomaticSelection()
        }
        Self.queue.async { [weak self] in
            var reply: Reply
            if loggingOut {
                if let directory = logoutDirectory {
                    reply = Self.call(["op": "logout", "dir": directory.path, "role": "ipad"])
                    if reply.ok {
                        do { try FileManager.default.removeItem(at: Self.logoutMarker(in: directory)) }
                        catch { reply.ok = false }
                    }
                } else {
                    _ = Self.call(["op": "stop"])
                    reply = Reply()
                }
            } else {
                reply = Self.call(["op": operation])
            }
            let outcome = reply
            DispatchQueue.main.async {
                guard let self, generation == self.generation else { return }
                self.closing = false
                if !outcome.ok { self.snapshot = Snapshot(state: .error) }
                self.signOutFailed = loggingOut && !outcome.ok
                self.signOutWarning = outcome.warning == "remote-revocation-unconfirmed"
            }
        }
    }

    private func start(open: ((URL) -> Void)? = nil, restart: Bool = false) {
        guard !Self.logoutPending else { return }
        generation += 1
        let generation = self.generation
        poll?.cancel()
        poll = nil
        polling = false
        enabled = true
        signOutWarning = false
        snapshot = Snapshot(state: .starting)
        if let open { beginAuthorization(open) }
        let displayName = UIDevice.current.name
        Self.queue.async { [weak self] in
            let started: Bool
            if restart { _ = Self.call(["op": "stop"]) }
            if let directory = try? Self.stateDirectory() {
                let response = Self.call(["op": "start", "dir": directory.path, "role": "ipad", "displayName": displayName])
                started = response.ok
            } else {
                started = false
            }
            DispatchQueue.main.async {
                guard let self, self.enabled, self.generation == generation else { return }
                if started {
                    self.refresh(generation: generation)
                } else {
                    self.showFailure()
                }
            }
        }
    }

    private func beginAuthorization(_ open: @escaping (URL) -> Void) {
        authorizing = true
        openedLogin = false
        requestedLogin = false
        openLogin = open
    }

    private func clearAuthorization() {
        openLogin = nil
        openedLogin = false
        requestedLogin = false
        authorizing = false
    }

    private func showFailure() {
        snapshot = Snapshot(state: .error)
        clearAuthorization()
    }

    private func requestLogin(generation: Int) {
        guard !requestedLogin else { return }
        requestedLogin = true
        Self.queue.async { [weak self] in
            let reply = Self.call(["op": "login"])
            DispatchQueue.main.async {
                guard let self, self.enabled, self.generation == generation, self.authorizing else { return }
                if !reply.ok { self.clearAuthorization() }
            }
        }
    }

    private func refresh(generation: Int) {
        guard enabled, self.generation == generation, !polling else { return }
        poll = nil
        polling = true
        Self.queue.async { [weak self] in
            let reply = Self.call(["op": "status"])
            DispatchQueue.main.async {
                guard let self, self.enabled, generation == self.generation else { return }
                self.polling = false
                let state = reply.ok ? reply.state ?? .error : .error
                let peers = (reply.peers ?? []).map {
                    Peer(id: $0.id, name: SafeText.label($0.name), online: $0.online,
                         displayName: $0.displayName.map { SafeText.label($0) })
                }
                let updated = Snapshot(state: state, peers: state == .running ? peers : [], name: reply.name.map { SafeText.label($0) },
                                       account: reply.account.map { SafeText.label($0) }, tailnet: reply.tailnet.map { SafeText.label($0) })
                if self.snapshot.state == .running, state != .running { self.disconnectRevision += 1 }
                if self.snapshot != updated { self.snapshot = updated }
                if state == .running || state == .needsApproval {
                    UserDefaults.standard.set(true, forKey: Self.enabledKey)
                }
                if self.authorizing {
                    switch state {
                    case .running, .needsApproval, .error, .stopped: self.clearAuthorization()
                    case .needsLogin:
                        if !self.requestedLogin {
                            self.requestLogin(generation: generation)
                        } else if !self.openedLogin, UIApplication.shared.applicationState == .active,
                                  let open = self.openLogin, let url = reply.authURL, Self.isLoginURL(url) {
                            self.openedLogin = true
                            open(url)
                        }
                    case .starting: break
                    }
                }
                let next = DispatchWorkItem { [weak self] in self?.refresh(generation: generation) }
                self.poll = next
                DispatchQueue.main.asyncAfter(deadline: .now() + (state == .running ? 4 : 1), execute: next)
            }
        }
    }

    private static func isLoginURL(_ url: URL) -> Bool {
        url.scheme == "https" && ["login.tailscale.com", "controlplane.tailscale.com"].contains(url.host ?? "") &&
            url.user == nil && url.password == nil && url.port == nil && url.query == nil && url.fragment == nil &&
            url.path.range(of: "^/a/[A-Za-z0-9_-]{1,256}$", options: .regularExpression) != nil
    }

    // MARK: Native queue

    static func dial(peerID: String, replyOn callbackQueue: DispatchQueue, canStart: @escaping () -> Bool, done: @escaping (Bridge?) -> Void) {
        queue.async {
            guard canStart() else { callbackQueue.async { done(nil) }; return }
            let reply = call(["op": "dial", "peer": peerID])
            let bridge = acceptBridge(reply)
            callbackQueue.async { done(bridge) }
        }
    }

    private static func acceptBridge(_ reply: Reply) -> Bridge? {
        guard reply.ok, let handle = reply.handle, !handle.isEmpty else { return nil }
        if let port = reply.port, port > 0, let hex = reply.token, hex.utf8.count == 64 {
            let digits = Array(hex.utf8)
            let bytes = stride(from: 0, to: digits.count, by: 2).compactMap { index in
                UInt8(String(decoding: digits[index...index + 1], as: UTF8.self), radix: 16)
            }
            if bytes.count == 32 { return Bridge(port: port, handle: handle, token: Data(bytes)) }
        }
        _ = call(["op": "close", "handle": handle])
        return nil
    }

    private static func call(_ request: [String: String]) -> Reply {
        guard let bytes = try? JSONEncoder().encode(request) else { return Reply() }
        let response = AppShareNetwork.call(String(decoding: bytes, as: UTF8.self))
        return (try? JSONDecoder().decode(Reply.self, from: Data(response.utf8))) ?? Reply()
    }

    private static var stateLocation: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AppShareTailscale", isDirectory: true)
    }

    private static var logoutPending: Bool {
        guard let state = stateLocation else { return false }
        return FileManager.default.fileExists(atPath: logoutMarker(in: state).path)
    }

    private static func logoutMarker(in state: URL) -> URL {
        state.appendingPathComponent("logout-pending")
    }

    private static func prepareLogout() throws -> URL {
        let state = try stateDirectory()
        try Data([1]).write(to: logoutMarker(in: state), options: .atomic)
        return state
    }

    private static func stateDirectory() throws -> URL {
        let files = FileManager.default
        guard var state = stateLocation else { throw CocoaError(.fileNoSuchFile) }
        try files.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try state.setResourceValues(values)
        return state
    }
}
