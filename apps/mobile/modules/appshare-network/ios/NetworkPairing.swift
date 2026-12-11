import CryptoKit
import Foundation

// QR redemption, kept entirely native. The raw link secret, the device key
// and the dial/close tokens never cross JavaScript and never enter a generic
// dial: redemption runs in process, one bridge per attempt, released in
// `defer`, with the secret zeroed before return. QR intake is native-only:
// the link enters as a parsed `EmbeddedPairLink` from the future native
// scanner, never as a URL string from JavaScript (a JS string cannot be
// wiped, and the Expo boundary exposes no URL parameter).
//
// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/StreamClient+Remote.swift (`pairEmbedded(peer:link:)`,
//     exchange, showComparison/accept/decline/endComparison, afterComparison,
//     paired, comparisonReplyDeadline hold)
//   vendor/sill/iOSClient/RemoteConnector.swift (pairing dial: one address at
//     a time, pinned to the link's key; a relay is refused before a byte is
//     sent; `appshare-pair/1`)
//   vendor/sill/iOSClient/EmbeddedBridgeFramer.swift (proof preamble)
//   vendor/sill/Sources/StreamProtocol/EmbeddedPairLink.swift,
//     Pairing.swift, PairingPAKE.swift, RemoteTLS.swift (client half),
//     Remote.swift (PairRequest/PairResult/PairCompareAnswer)
// See this module's README for the notice.
//
// Lifecycle (upstream `exchange` QR path + `afterComparison`):
// kind 19 (proof_D, compare: true) → show the six digits → the person's
// Codes Match/Don't Match → accept sends PairCompareAnswer → read the held
// kind 20 (75 s) → check ok, proof_M, derived Mac ID, 32-byte recognition
// key → save only when accepted (or at once for an older Mac whose kind 20
// carries no `compared`). Decline, mismatch, refusal or timeout closes the
// channel and saves nothing.
//
// `PairingExchange.run` is parameterized over `PairingChannel`: production
// uses the NW pairing channel in SessionDialer.swift; the offline proof uses
// `FakePairingChannel` with scripted kind-20 payloads. Save/no-save rules
// live in `validate`, which the proof calls directly as well.
//
// No Expo import, so the simulator-SDK typecheck covers this file.

/// What the pinned pairing session must do. Production: dial the peer's
/// bridge, complete TLS `appshare-pair/1` pinned to the link key, exchange
/// kind 19/20 and close. Offline proof: a scripted fake with the same contract.
protocol PairingChannel {
    /// The Mac's key as the TLS session saw it (the pin). Checked against the
    /// link key before a byte is sent.
    var tlsPin: Data { get }
    /// This device's key fingerprint as the session built it.
    var deviceFingerprint: Data { get }
    func sendPairRequest(_ request: PairRequest) async throws
    /// The held kind 20. Throws on timeout, refusal-by-transport, or cancel.
    func readResult(deadline: TimeInterval) async throws -> PairResult
    func sendCompareAnswer(_ answer: PairCompareAnswer) async throws
    func close()
}

/// The verified outcome: the only path that may write `PairedMacs`. The host
/// ID is preserved from the session pin (`MacID.make`), never from the
/// network payload alone.
struct VerifiedPairing: Equatable {
    var peer: String
    var appID: String
    /// base64url pin, the public Mac identity for the reply envelope.
    var macKey: String
    var environmentID: String
    var mac: PairedMac
}

enum NetworkPairing {
    enum Failure: Error, Equatable {
        case invalidLink
        case peerMismatch(expected: String)
        case pinMismatch
        case unverifiedPeer
        case proofRejected
        case denied
        case timeout
        case refused(String)
        case cancelled
    }

    /// The UI-safe pairing state. `code` is the six-digit comparison for the
    /// native compare card (shown openly on the Mac too); it is not a secret.
    /// Everything else is phases and names.
    struct ViewState: Equatable {
        enum Phase: String, Equatable { case idle, waiting, comparing, failed, succeeded }
        var phase: Phase = .idle
        var code: String?
        var mac: String?
        var error: String?
    }

    // MARK: - Result validation (pure save/no-save decision)

    /// The production gate, called on the held kind 20. Saves nothing by
    /// itself: it returns the verified record, and only `.success` + an
    /// accepted comparison may reach `PairedMacs.saving`.
    ///
    /// - `result.ok` must be true (a refused pairing names a safe `reason`).
    /// - `result.proof` must verify against the QR key and both session
    ///   fingerprints (constant time).
    /// - `result.macID` must equal the ID derived from the session pin: a
    ///   matching HMAC binds the fingerprints but does not authenticate the
    ///   ID the Mac claims.
    /// - `result.recognitionKey` must decode to 32 bytes.
    /// - `result.compared == true` requires `localAccepted` (both people
    ///   said yes); a kind 20 without `compared` (an older Mac) saves at once,
    ///   as before.
    static func validate(result: PairResult,
                         key: SymmetricKey,
                         pin: Data,
                         deviceFingerprint: Data,
                         localAccepted: Bool) -> Result<(macID: String, recognitionKey: String, name: String), Failure> {
        guard result.ok else {
            if let reason = result.reason, Self.isKnownRefusal(reason) { return .failure(.refused(reason)) }
            return .failure(.refused("refused"))
        }
        guard let proofB64 = result.proof, let proof = Base64URL.decode(proofB64),
              PairingProof.isValidMacProof(proof, key: key, macFingerprint: pin,
                                           deviceFingerprint: deviceFingerprint) else {
            return .failure(.proofRejected)
        }
        let derived = MacID.make(fingerprint: pin)
        guard let macID = result.macID, !macID.isEmpty, macID == derived else {
            return .failure(.proofRejected)
        }
        guard let recognition = result.recognitionKey,
              Base64URL.decode(recognition)?.count == 32 else {
            return .failure(.proofRejected)
        }
        guard let name = result.name, !SafeLabel.isEmpty(name) else {
            return .failure(.proofRejected)
        }
        if result.compared == true, !localAccepted {
            return .failure(.denied)
        }
        return .success((macID: macID, recognitionKey: recognition, name: SafeLabel.clean(name)))
    }

    /// Refusal reasons the host sends. Anything else is folded to `refused`
    /// so a future reason cannot leak host wording to JS.
    static func isKnownRefusal(_ reason: String) -> Bool {
        ["code", "closed", "expired", "stopped", "busy", "declined"].contains(reason)
    }

    // MARK: - Exchange

    /// Runs one QR redemption against an opened channel. The link secret is
    /// the caller's to wipe; this function never stores it.
    ///
    /// - `open`: dials the bridge and completes pinned TLS; nil means the
    ///   peer is unreachable (safe `not-paired`, nothing written).
    /// - `decide`: shows `code` for `mac` on the native compare card and
    ///   returns the person's answer. The proof injects its decision.
    /// - `existing`: the current store, for the saved-conflict refusal.
    /// - `note`: state updates for the UI-safe `pairingState`.
    static func run(link: EmbeddedPairLink,
                    selectedPeer: String?,
                    existing: [PairedMac],
                    environmentID: (String) -> String,
                    deviceName: String,
                    deviceModel: String?,
                    open: (EmbeddedPairLink) async throws -> (any PairingChannel)?,
                    decide: @escaping (String, String) async -> Bool,
                    note: (ViewState) -> Void = { _ in }) async -> Result<VerifiedPairing, Failure> {
        if let selectedPeer, selectedPeer != link.node {
            return .failure(.peerMismatch(expected: selectedPeer))
        }
        if PairedMacs.conflicts(peer: link.node, fingerprint: link.fingerprint, in: existing) {
            return .failure(.pinMismatch)
        }
        guard let channel = try? await open(link) else {
            return .failure(.unverifiedPeer)
        }
        defer { channel.close() }
        if Task.isCancelled { return .failure(.cancelled) }
        // The pin is the whole of trust: a relay presenting its own key is
        // refused before a byte is sent.
        guard channel.tlsPin == link.fingerprint else {
            return .failure(.pinMismatch)
        }
        let key = PairingProof.qrKey(secret: link.secret)
        let proofD = PairingProof.deviceProof(key: key, deviceFingerprint: channel.deviceFingerprint,
                                              macFingerprint: link.fingerprint)
        do {
            try await channel.sendPairRequest(PairRequest(method: PairRequest.qr,
                                                          proof: Base64URL.encode(proofD),
                                                          name: deviceName,
                                                          model: deviceModel,
                                                          compare: true))
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(.unverifiedPeer)
        }
        // The six digits both screens show, computed locally from the
        // proof_M this device expects. Never sent.
        let expectedM = PairingProof.macProof(key: key, macFingerprint: link.fingerprint,
                                              deviceFingerprint: channel.deviceFingerprint)
        let code = PairingCompareCode.code(macProof: expectedM)
        note(ViewState(phase: .comparing, code: code, mac: nil, error: nil))
        let accepted: Bool
        do {
            accepted = try await withTimeout(seconds: PairingWire.comparisonReplyDeadline) {
                await decide(code, "")
            }
        } catch {
            return .failure(error is CancellationError ? .cancelled : .timeout)
        }
        guard accepted else {
            return .failure(.denied)
        }
        do {
            try await channel.sendCompareAnswer(PairCompareAnswer(accepted: true))
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(.unverifiedPeer)
        }
        let result: PairResult
        do {
            result = try await channel.readResult(deadline: PairingWire.comparisonReplyDeadline)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(.timeout)
        }
        switch validate(result: result, key: key, pin: link.fingerprint,
                        deviceFingerprint: channel.deviceFingerprint, localAccepted: true) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let checked):
            let macKey = Base64URL.encode(link.fingerprint)
            let mac = PairedMac(peer: link.node, macID: checked.macID, fingerprint: macKey,
                                recognitionKey: checked.recognitionKey, name: checked.name)
            return .success(VerifiedPairing(peer: link.node, appID: checked.macID, macKey: macKey,
                                            environmentID: environmentID(link.node), mac: mac))
        }
    }

    /// The safe reply: stable IDs and the public pin only. No identity,
    /// proof, token, secret, handle or login URL.
    static func safeReply(_ verified: VerifiedPairing) -> String {
        let object: [String: Any] = [
            "ok": true,
            "peer": verified.peer,
            "appId": verified.appID,
            "macKey": verified.macKey,
            "environmentId": verified.environmentID,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }

    static func safeError(_ code: String) -> String {
        AppShareNetworkPolicy.deny(code)
    }

    /// Maps an exchange failure to the safe Expo error code.
    static func safeCode(_ failure: Failure) -> String {
        switch failure {
        case .invalidLink: return "invalid-request"
        case .peerMismatch: return "wrong-mac"
        case .pinMismatch: return "identity-mismatch"
        case .unverifiedPeer: return "not-paired"
        case .proofRejected: return "proof-rejected"
        case .denied: return "denied"
        case .timeout: return "timeout"
        case .refused(let reason): return isKnownRefusal(reason) ? "refused-\(reason)" : "refused"
        case .cancelled: return "cancelled"
        }
    }

    // MARK: - Timeout helper

    /// Runs `work` with a wall-clock deadline. A task that outlives the
    /// deadline is cancelled and the waiter throws `TimeoutError`.
    struct TimeoutError: Error {}
    static func withTimeout<T>(seconds: TimeInterval, work: @escaping () async -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            guard let value = try await group.next() else { throw TimeoutError() }
            group.cancelAll()
            return value
        }
    }
}

/// Display-label hygiene for names the Mac reports. Labels are UI text, never
/// authorization; empties and overlong names are refused at the save gate.
enum SafeLabel {
    static let maxName = 256
    static func clean(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(maxName))
    }
    static func isEmpty(_ name: String) -> Bool {
        clean(name).isEmpty
    }
}

// MARK: - Pairing coordinator (native compare lifecycle, UI-safe surface)

/// Owns one pairing attempt for the native compare card. The scanner starts
/// it; the card answers through `answer(_:)`; `cancel()` ends it. All state
/// reads are lock-guarded and carry no secrets.
final class PairingCoordinator {
    private let lock = NSLock()
    private var state = NetworkPairing.ViewState()
    private var task: Task<Void, Never>?
    private var decision: CheckedContinuation<Bool, Never>?
    private var cancelledGeneration = 0
    private var generation = 0

    func snapshot() -> NetworkPairing.ViewState {
        lock.withLock { state }
    }

    private func setState(_ next: NetworkPairing.ViewState) {
        lock.withLock { state = next }
    }

    /// The person's answer to the six digits. Late answers (after cancel or
    /// completion) are dropped.
    func answer(_ accepted: Bool) {
        let continuation: CheckedContinuation<Bool, Never>? = lock.withLock {
            let pending = decision
            decision = nil
            return pending
        }
        continuation?.resume(returning: accepted)
    }

    /// Ends the attempt: no save, no further callbacks drive state. Bumps the
    /// generation so an in-flight exchange outcome is dropped (never saved).
    func cancel() {
        lock.withLock {
            generation += 1
            cancelledGeneration += 1
            task?.cancel()
            task = nil
            if let pending = decision {
                decision = nil
                pending.resume(returning: false)
            }
            state = NetworkPairing.ViewState(phase: .idle, code: nil, mac: nil, error: nil)
        }
    }

    /// Starts one attempt. A running attempt is cancelled first. The link
    /// secret is the caller's to wipe; `onVerified` runs with the outcome and
    /// persists only on success.
    func start(link: EmbeddedPairLink,
               selectedPeer: String?,
               existing: [PairedMac],
               environmentID: @escaping (String) -> String,
               deviceName: String,
               deviceModel: String?,
               open: @escaping (EmbeddedPairLink) async throws -> (any PairingChannel)?,
               onVerified: @escaping (Result<VerifiedPairing, NetworkPairing.Failure>) -> Void) {
        cancel()
        let attempt: Int = lock.withLock {
            generation += 1
            return generation
        }
        setState(NetworkPairing.ViewState(phase: .waiting, code: nil, mac: nil, error: nil))
        task = Task { [weak self] in
            guard let self else { return }
            var owned = link
            defer { EmbeddedPairLink.wipe(&owned.secret) }
            let outcome = await NetworkPairing.run(
                link: owned, selectedPeer: selectedPeer, existing: existing,
                environmentID: environmentID, deviceName: deviceName, deviceModel: deviceModel,
                open: open,
                decide: { code, _ in
                    let current: Int = self.lock.withLock { self.generation }
                    guard current == attempt else { return false }
                    self.setState(NetworkPairing.ViewState(phase: .comparing, code: code, mac: nil, error: nil))
                    return await withCheckedContinuation { (next: CheckedContinuation<Bool, Never>) in
                        let mine: Bool = self.lock.withLock {
                            guard self.generation == attempt else { return false }
                            self.decision = next
                            return true
                        }
                        if !mine { next.resume(returning: false) }
                    }
                },
                note: { _ in })
            let current: Int = lock.withLock { self.generation }
            guard current == attempt else { return }
            switch outcome {
            case .success:
                setState(NetworkPairing.ViewState(phase: .succeeded, code: nil, mac: nil, error: nil))
            case .failure(let failure):
                setState(NetworkPairing.ViewState(phase: .failed, code: nil, mac: nil,
                                                  error: NetworkPairing.safeCode(failure)))
            }
            onVerified(outcome)
        }
    }
}
