import AppKit
import AppShareNetwork
import Observation
import SillHostCore
import StreamProtocol

@MainActor @Observable
final class TailscaleHost {
    enum State: Equatable {
        case signedOut, connecting, signInNeeded, waitingForBrowser, approvalNeeded
        case connected, signingOut, error(String)

        var title: String {
            switch self {
            case .signedOut: "Signed out"
            case .connecting: "Connecting…"
            case .signInNeeded: "Sign-in needed"
            case .waitingForBrowser: "Waiting for sign-in"
            case .approvalNeeded: "Waiting for device approval"
            case .connected: "Connected"
            case .signingOut: "Signing out…"
            case .error(let message): message
            }
        }

        var connected: Bool { self == .connected }
    }

    struct Identity: Equatable {
        var node: String?
        var device: String
        var account: String
        var tailnet: String
    }

    private(set) var state = State.signedOut
    private(set) var canSignOut = false
    private(set) var identity: Identity?
    private(set) var signOutNotice: String?

    private struct Reply: Decodable, Sendable {
        var ok: Bool
        var state: String?
        var selfID: String?
        var name: String?
        var displayName: String?
        var account: String?
        var tailnet: String?
        var authURL: String?
        var generation: String?
        var peer: String?
        var remoteRevoked: Bool?
    }

    private nonisolated static let queue = DispatchQueue(label: "AppShare.Tailscale")
    private nonisolated static let claimQueue = DispatchQueue(label: "AppShare.Tailscale.Claim", attributes: .concurrent)
    private static let restoreKey = "AppShareTailscaleSignedIn"
    private static let logoutKey = "AppShareTailscaleLogoutPending"
    @ObservationIgnored private weak var remote: RemoteAccess?
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var backend: UUID?
    @ObservationIgnored private var publication: String?
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var requestedSignIn = false
    @ObservationIgnored private var loginIssued = false
    @ObservationIgnored private var shuttingDown = false

    var canSignIn: Bool {
        guard remote != nil, !shuttingDown else { return false }
        switch state {
        case .signedOut, .signInNeeded, .waitingForBrowser: return true
        case .error: return UserDefaults.standard.bool(forKey: Self.restoreKey)
        default: return false
        }
    }

    func restore(remote: RemoteAccess) {
        guard !shuttingDown else { return }
        if remote.identity != nil { self.remote = remote }
        if UserDefaults.standard.bool(forKey: Self.logoutKey) {
            canSignOut = true
            signOut()
        } else if self.remote == nil {
            state = .error("AppShare couldn’t load this Mac’s pairing identity.")
        } else if UserDefaults.standard.bool(forKey: Self.restoreKey) {
            start()
        }
    }

    func signIn() {
        guard canSignIn else { return }
        if case .error = state {
            reset()
            Self.queue.async { _ = Self.invoke("stop") }
        }
        requestedSignIn = true
        loginIssued = false
        signOutNotice = nil
        if poller == nil {
            UserDefaults.standard.set(true, forKey: Self.restoreKey)
            start()
        }
        state = .waitingForBrowser
    }

    func signOut() {
        guard canSignOut, state != .signingOut, !shuttingDown else { return }
        UserDefaults.standard.set(true, forKey: Self.logoutKey)
        UserDefaults.standard.removeObject(forKey: Self.restoreKey)
        let id = reset()
        state = .signingOut
        Task {
            let reply = await Self.callWithDirectory("logout")
            guard epoch == id else { return }
            if reply.ok { UserDefaults.standard.removeObject(forKey: Self.logoutKey) }
            canSignOut = !reply.ok
            state = reply.ok ? .signedOut : .error("Sign-out couldn’t finish. Try again.")
            if reply.ok, reply.remoteRevoked != true {
                signOutNotice = "Signed out on this Mac. Tailscale couldn’t confirm that it revoked the device."
            }
        }
    }

    func stop() -> DispatchGroup? {
        shuttingDown = true
        guard canSignOut else { return nil }
        reset()
        // Only this process's node is stopped. Its account is restored on the next app launch.
        let stopped = DispatchGroup()
        Self.queue.async(group: stopped) { _ = Self.invoke("stop") }
        return stopped
    }

    @discardableResult
    private func reset() -> UUID {
        epoch = UUID()
        poller?.cancel()
        poller = nil
        requestedSignIn = false
        loginIssued = false
        dropBackend()
        return epoch
    }

    private func start() {
        guard poller == nil else { return }
        epoch = UUID()
        let id = epoch
        state = .connecting
        canSignOut = true
        poller = Task { [weak self] in
            let reply = await Self.callWithDirectory("start")
            guard let self, self.epoch == id else { return }
            guard reply.ok else {
                self.poller = nil
                self.state = .error("Tailscale couldn’t start.")
                return
            }
            while !Task.isCancelled {
                let reply = await Self.call("status")
                guard self.epoch == id else { return }
                await self.update(reply, epoch: id)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func update(_ status: Reply, epoch id: UUID) async {
        if status.ok, status.state == "running" {
            requestedSignIn = false
            loginIssued = false
            if let node = identity?.node, node != status.selfID { dropBackend() }
            if backend == nil { beginBackend(epoch: id) }
            if let publication, !publication.isEmpty {
                let current = Identity(node: status.selfID, device: SafeText.label(status.displayName ?? status.name ?? ""),
                                       account: SafeText.label(status.account ?? ""), tailnet: SafeText.label(status.tailnet ?? ""))
                if identity != current { identity = current }
                if state != .connected { state = .connected }
            }
            return
        }
        dropBackend()
        switch status.state {
        case "starting":
            state = requestedSignIn ? .waitingForBrowser : .connecting
        case "needsLogin":
            guard requestedSignIn else {
                if state != .waitingForBrowser { state = .signInNeeded }
                return
            }
            if !loginIssued {
                loginIssued = true
                let login = await Self.call("login")
                guard epoch == id else { return }
                if !login.ok {
                    loginIssued = false
                }
                return
            }
            if let raw = status.authURL, let url = Self.loginURL(raw) {
                requestedSignIn = false
                state = NSWorkspace.shared.open(url) ? .waitingForBrowser : .signInNeeded
            }
        case "needsApproval":
            requestedSignIn = false
            state = .approvalNeeded
        default:
            state = .error("Tailscale disconnected.")
        }
    }

    private func beginBackend(epoch id: UUID) {
        guard let remote else { return }
        state = .connecting
        let ingress = UUID()
        backend = ingress
        let claim: @Sendable (Int, Int, @escaping @Sendable (String?) -> Void) -> Void = { [weak self] port, sourcePort, reply in
            Task { @MainActor in
                guard let self, self.epoch == id, self.backend == ingress, let generation = self.publication else {
                    reply(nil)
                    return
                }
                let peer = await Self.claim(port: port, sourcePort: sourcePort, generation: generation)
                reply(self.epoch == id && self.backend == ingress && self.publication == generation ? peer : nil)
            }
        }
        if !remote.startTailscaleIngress(ingress, claim: claim, listener: { [weak self] listener in
            guard let self, self.epoch == id, self.backend == ingress else { return }
            switch listener {
            case .listening(let port) where port > 0: self.publishBackend(port, ingress: ingress, epoch: id)
            case .failed, .portInUse:
                self.dropBackend()
                self.state = .error("AppShare couldn’t open its Tailscale listener.")
            default: break
            }
        }) {
            dropBackend()
            state = .error("AppShare couldn’t open its Tailscale listener.")
        }
    }

    private func publishBackend(_ port: Int, ingress: UUID, epoch id: UUID) {
        Task {
            guard epoch == id, backend == ingress else { return }
            let reply = await Self.call("serve", port: port)
            guard epoch == id, backend == ingress else { return }
            if reply.ok, let generation = reply.generation, !generation.isEmpty, remote?.activateTailscaleIngress(ingress) == true {
                publication = generation
                return
            }
            dropBackend()
            state = .error("AppShare couldn’t accept Tailscale connections.")
        }
    }

    private func dropBackend() {
        guard backend != nil else { return }
        backend = nil
        publication = nil
        identity = nil
        remote?.stopTailscaleIngress()
        Self.queue.async { _ = Self.invoke("unserve") }
    }

    private nonisolated static func loginURL(_ raw: String) -> URL? {
        guard let parts = URLComponents(string: raw), parts.scheme == "https",
              parts.host == "login.tailscale.com" || parts.host == "controlplane.tailscale.com",
              parts.port == nil, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.percentEncodedPath.hasPrefix("/a/") else { return nil }
        let pathToken = parts.percentEncodedPath.dropFirst(3)
        guard (1...256).contains(pathToken.count), pathToken.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }) else { return nil }
        return parts.url
    }

    private nonisolated static func callWithDirectory(_ operation: String) async -> Reply {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let directory = try? privateDirectory() else {
                    continuation.resume(returning: Reply(ok: false))
                    return
                }
                let displayName = operation == "start" ? SafeText.label(Host.current().localizedName ?? "Mac") : nil
                continuation.resume(returning: invoke(operation, directory: directory.path, displayName: displayName))
            }
        }
    }

    private nonisolated static func privateDirectory() throws -> URL {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let app = support.appendingPathComponent("AppShare", isDirectory: true)
        let node = app.appendingPathComponent("Tailscale", isDirectory: true)
        for directory in [app, node] {
            if !fm.fileExists(atPath: directory.path) {
                try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            let attributes = try fm.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
                throw CocoaError(.fileReadNoPermission)
            }
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: node.path)
        var excluded = node
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        return excluded
    }

    private nonisolated static func call(_ operation: String, port: Int? = nil) async -> Reply {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: invoke(operation, port: port)) }
        }
    }

    private nonisolated static func claim(port: Int, sourcePort: Int, generation: String) async -> String? {
        let reply = await withCheckedContinuation { continuation in
            claimQueue.async {
                continuation.resume(returning: invoke("claimIngress", port: port, sourcePort: sourcePort, generation: generation))
            }
        }
        return reply.ok ? reply.peer : nil
    }

    private nonisolated static func invoke(_ operation: String, port: Int? = nil, directory: String? = nil,
                                           sourcePort: Int? = nil, generation: String? = nil, displayName: String? = nil) -> Reply {
        var request: [String: Any] = ["op": operation]
        if let port { request["port"] = port }
        if let directory { request["dir"] = directory; request["role"] = "mac" }
        if let sourcePort { request["sourcePort"] = sourcePort }
        if let generation { request["generation"] = generation }
        if let displayName { request["displayName"] = displayName }
        guard let encoded = try? JSONSerialization.data(withJSONObject: request),
              let decoded = try? JSONDecoder().decode(Reply.self, from: Data(AppShareNetwork.call(String(decoding: encoded, as: UTF8.self)).utf8))
        else { return Reply(ok: false) }
        return decoded
    }
}
