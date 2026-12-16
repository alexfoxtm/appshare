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
//     paired, comparison hold, busy retry)
//   vendor/sill/iOSClient/RemoteConnector.swift (pairing dial: one address at
//     a time, pinned to the link's key; a relay is refused before a byte is
//     sent; `appshare-pair/1`)
//   vendor/sill/iOSClient/EmbeddedBridgeFramer.swift (proof preamble)
//   vendor/sill/Sources/StreamProtocol/EmbeddedPairLink.swift,
//     Pairing.swift, PairingPAKE.swift, RemoteTLS.swift (client half),
//     Remote.swift (PairRequest/PairResult/PairCompareAnswer)
// See this module's README for the notice.
//
// Lifecycle (upstream `exchange` QR path + `afterComparison`): kind 19
// (proof_D, `compare: true`) goes out, the kind-20 read is armed at once,
// and the six digits show while both are in flight. Whichever finishes
// first drives:
// - Host first: a refusal surfaces its reason (one bounded `busy` retry on a
//   fresh channel after the hinted backoff); a grant saves only when it says
//   the Mac compared AND this device's person accepted the same digits,
//   else `denied` (no one-sided grant).
// - User first: Codes Match sends `PairCompareAnswer` only while no result
//   is in (a send failure keeps the held read, so a buffered result still
//   counts and no second read is started); Don't Match closes and sends
//   nothing.
// Decline, mismatch, refusal, timeout, expiry or cancel closes the owned
// channel before joining the children. One absolute end-to-end deadline
// covers open, the first send, the header, the body and the user wait; task
// cancellation closes the owned channel too, which reclaims every suspended
// receive and decision without a user tap.
//
// `PairingExchange.run` is parameterized over `PairingChannel`: production
// uses the NW pairing channel in SessionDialer.swift; the offline proof uses
// a scripted fake with the same contract (order-aware: results can arrive
// before, during or after the decision). Save/no-save rules live in
// `validate`, which the proof calls directly as well.
//
// No Expo import, so the simulator-SDK typecheck covers this file.

// MARK: - Exchange bounds

/// One end-to-end deadline (`overall`, covering frame header, body and user
/// wait) plus the read backup (`read`). Production values mirror upstream
/// (`comparisonReplyDeadline`); the proof injects short ones.
struct PairingTimeouts: Equatable {
    var overall: TimeInterval
    var read: TimeInterval
    static let production = PairingTimeouts(overall: PairingWire.comparisonReplyDeadline,
                                            read: PairingWire.comparisonReplyDeadline)
}

/// Whether the person accepted the digits. The race marks it the moment
/// Codes Match lands, and the attempt deadline in `run` reads it, so a
/// Mac answer lost after acceptance reports `unconfirmed` (the Mac may have
/// trusted this device) instead of a plain timeout.
final class PairingAcceptance: @unchecked Sendable {
    private let lock = NSLock()
    private var accepted = false

    func markAccepted() { lock.withLock { accepted = true } }
    var didAccept: Bool { lock.withLock { accepted } }
}

// MARK: - Channel

/// What the pinned pairing session must do. Production: dial the peer's
/// bridge, complete TLS `appshare-pair/1` pinned to the link key, exchange
/// kind 19/20 and close. Offline proof: a scripted fake with the same contract.
protocol PairingChannel {
    /// The Mac's key as the TLS session saw it (the pin). Checked against the
    /// link key before a byte is sent.
    var tlsPin: Data { get }
    /// This device's key fingerprint as the session saw it.
    var deviceFingerprint: Data { get }
    func sendPairRequest(_ request: PairRequest) async throws
    /// The held kind 20. Throws on timeout, refusal-by-transport, or close.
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
    var deviceDigest: Data
}

enum NetworkPairing {
    enum Failure: Error, Equatable {
        case invalidLink
        case peerMismatch(expected: String)
        case pinMismatch
        /// The Mac named by the code is already saved on this device with a
        /// current trust: nothing is sent and the person is pointed at the
        /// saved list.
        case duplicate
        /// The Mac is saved but its trust is old (blocked, retired or the
        /// device key changed): the person must forget it before pairing.
        case rePairRequired
        case unverifiedPeer
        case proofRejected
        case denied
        case timeout
        /// The person accepted the digits (Codes Match) but the Mac's answer
        /// was lost. The Mac may have trusted this device anyway, so the
        /// person is told to check Devices on the Mac.
        case unconfirmed
        case refused(String)
        case cancelled
        /// No route or bridge (or the engine binary missing). Distinct from
        /// an unreachable peer so the card can say so.
        case bridgeUnavailable
        /// The Keychain group is unresolved, so no key could be read or made.
        /// Fail-closed with a legible code instead of `not-paired`.
        case identityUnavailable
    }

    /// The UI-safe pairing state. `code` is the six-digit comparison for the
    /// native compare card (shown openly on the Mac too); `mac` names the Mac
    /// the code belongs to. No secrets, tokens, URLs or key material.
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
    /// - `result.compared == true` AND `localAccepted` are both required
    ///   (both people said yes, mirroring `afterComparison`). A kind 20
    ///   without `compared` (an older Mac, or a grant that never asked) and
    ///   a compared result without the local accept are both refused: a new
    ///   Network QR never saves on one side's vote.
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
        // Both votes before any save: the Mac's comparison and this person's
        // acceptance. Missing either is a refusal, never a one-sided grant.
        guard result.compared == true, localAccepted else {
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
    ///   peer is unreachable (safe `not-paired`, nothing written). A throw
    ///   from a cancelled task maps to `cancelled`; a rethrown `DialError`
    ///   keeps its code (`timeout`, `cancelled`, `bridge-unavailable`,
    ///   `identity-unavailable`); any other throw means the peer is
    ///   unreachable.
    /// - `decide`: shows `code` for `macLabel` on the native compare card
    ///   and returns the person's answer. Started concurrently with the
    ///   kind-20 read; a send or decision that loses the race is dropped.
    /// - `existing`: the current store, for the saved-conflict refusal.
    /// - `saved`: a refusal decided from the whole saved store (Home rows
    ///   included) before any contact, or nil. Checked after the peer checks
    ///   and before the open, so an already-saved Mac is never dialed.
    /// - `timeouts`: the single end-to-end bound (production: 75 s). The
    ///   deadline is armed here, around open, the first send and the race,
    ///   and the owned channel is closed before the join on every terminal
    ///   path, so a silent peer or a held read can never strand the attempt.
    /// - `retriesLeft`: the one bounded `busy` retry, on a fresh channel,
    ///   after the hinted backoff.
    /// - `note`: state updates for the UI-safe `pairingState`.
    static func run(link: EmbeddedPairLink,
                    selectedPeer: String?,
                    existing: [PairedMac],
                    saved: Failure? = nil,
                    environmentID: @escaping (String) -> String,
                    deviceName: String,
                    deviceModel: String?,
                    macLabel: String,
                    open: @escaping (EmbeddedPairLink) async throws -> (any PairingChannel)?,
                    decide: @escaping (String, String) async -> Bool,
                    note: @escaping (ViewState) -> Void = { _ in },
                    timeouts: PairingTimeouts = .production,
                    retriesLeft: Int = 1) async -> Result<VerifiedPairing, Failure> {
        if let selectedPeer, selectedPeer != link.node {
            return .failure(.peerMismatch(expected: selectedPeer))
        }
        if let saved { return .failure(saved) }
        if PairedMacs.conflicts(peer: link.node, fingerprint: link.fingerprint, in: existing) {
            return .failure(.pinMismatch)
        }
        let box = PairingChannelBox()
        let acceptance = PairingAcceptance()
        let startedNanos = PairingClock.now()
        return await withTaskCancellationHandler(operation: {
            await withTaskGroup(of: Result<VerifiedPairing, Failure>.self) { group in
                group.addTask {
                    await attemptOnce(link: link, selectedPeer: selectedPeer, existing: existing,
                                      environmentID: environmentID, deviceName: deviceName,
                                      deviceModel: deviceModel, macLabel: macLabel, open: open,
                                      decide: decide, note: note, timeouts: timeouts,
                                      retriesLeft: retriesLeft, box: box, acceptance: acceptance,
                                      startedNanos: startedNanos)
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(timeouts.overall * 1_000_000_000))
                    if Task.isCancelled { return .failure(.cancelled) }
                    return .failure(.timeout)
                }
                let first: Result<VerifiedPairing, Failure> = await group.next() ?? .failure(.timeout)
                // Reclaim before the join on the deadline path; every other
                // terminal path closed the channel already (close is idempotent).
                if case .failure(.timeout) = first { box.close() }
                group.cancelAll()
                // An accepted person whose answer was lost may have left the
                // Mac trusting this device: say so instead of a plain timeout.
                if case .failure(.timeout) = first, acceptance.didAccept { return .failure(.unconfirmed) }
                return first
            }
        }, onCancel: {
            box.close()
        })
    }

    /// One attempt: open, pin check, first send, then the race. Every
    /// terminal path closes the owned channel. The one bounded `busy` retry
    /// recurses through `run` with a fresh channel, owner and deadline,
    /// after the hinted backoff.
    private static func attemptOnce(link: EmbeddedPairLink,
                                    selectedPeer: String?,
                                    existing: [PairedMac],
                                    environmentID: @escaping (String) -> String,
                                    deviceName: String,
                                    deviceModel: String?,
                                    macLabel: String,
                                    open: @escaping (EmbeddedPairLink) async throws -> (any PairingChannel)?,
                                    decide: @escaping (String, String) async -> Bool,
                                    note: @escaping (ViewState) -> Void,
                                    timeouts: PairingTimeouts,
                                    retriesLeft: Int,
                                    box: PairingChannelBox,
                                    acceptance: PairingAcceptance,
                                    startedNanos: UInt64) async -> Result<VerifiedPairing, Failure> {
        let channel: (any PairingChannel)?
        do {
            channel = try await open(link)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch let engineError as DialError where engineError == .cancelled {
            // Pre-TLS-start cancellation inside the production open path.
            return .failure(.cancelled)
        } catch let engineError as DialError where engineError == .timeout {
            // The whole-open bound elapsed before TLS was ready.
            return .failure(.timeout)
        } catch let engineError as DialError where engineError == .bridgeUnavailable {
            // No route or bridge (or the engine binary missing).
            return .failure(.bridgeUnavailable)
        } catch let engineError as DialError where engineError == .identityUnavailable {
            // The Keychain group is unresolved: fail closed with a legible code.
            return .failure(.identityUnavailable)
        } catch {
            return .failure(.unverifiedPeer)
        }
        guard let channel else {
            return .failure(.unverifiedPeer)
        }
        box.set(channel)
        if Task.isCancelled { box.close(); return .failure(.cancelled) }
        // The pin is the whole of trust: a relay presenting its own key is
        // refused before a byte is sent.
        guard channel.tlsPin == link.fingerprint else {
            box.close()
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
            box.close()
            return .failure(.cancelled)
        } catch {
            box.close()
            return .failure(.unverifiedPeer)
        }
        // The six digits both screens show, computed locally from the
        // proof_M this device expects. Never sent.
        let expectedM = PairingProof.macProof(key: key, macFingerprint: link.fingerprint,
                                              deviceFingerprint: channel.deviceFingerprint)
        let code = PairingCompareCode.code(macProof: expectedM)
        // One absolute deadline from the attempt start: open and the first
        // send already spent part of it (monotonic: wall-clock steps cannot
        // extend the attempt).
        let remaining = timeouts.overall - PairingClock.elapsed(since: startedNanos)
        guard remaining > 0 else { box.close(); return .failure(.timeout) }
        let (outcome, busyHint) = await race(link: link, channel: channel, key: key, code: code,
                                             macLabel: macLabel, decide: decide, note: note,
                                             environmentID: environmentID, acceptance: acceptance,
                                             timeouts: PairingTimeouts(overall: remaining, read: timeouts.read))
        box.close()
        // One bounded `busy` retry, on a freshly opened channel: the host
        // closed the first connection within 250 ms of its kind 20. The
        // retry waits the hinted backoff first (cancellably), so it does not
        // hit the same busy window again.
        if case .failure(.refused("busy")) = outcome, retriesLeft > 0 {
            do {
                try await Task.sleep(nanoseconds: UInt64(PairingWire.busyBackoff(retryAfter: busyHint) * 1_000_000_000))
            } catch {
                return .failure(.cancelled)
            }
            if Task.isCancelled { return .failure(.cancelled) }
            return await run(link: link, selectedPeer: selectedPeer, existing: existing,
                             environmentID: environmentID, deviceName: deviceName,
                             deviceModel: deviceModel, macLabel: macLabel, open: open,
                             decide: decide, note: note, timeouts: timeouts,
                             retriesLeft: retriesLeft - 1)
        }
        return outcome
    }

    /// The concurrent race: the held kind 20 against the person's answer,
    /// under the remaining end-to-end deadline. Task cancellation closes the
    /// channel, which reclaims both suspended children without a user tap.
    /// Every terminal path closes the owned channel before joining the
    /// group. On a compare-answer send failure the held read is kept: the
    /// Mac's kind 20 may already be buffered, and a second framed read on
    /// the same stream would race it (or parse its body as a header). The
    /// loop then waits for the original read's `.result`/`.expired`, bounded
    /// by the deadline child. Returns the outcome with the `busy` hint (if
    /// any) for the bounded retry.
    private static func race(link: EmbeddedPairLink,
                             channel: any PairingChannel,
                             key: SymmetricKey,
                             code: String,
                             macLabel: String,
                             decide: @escaping (String, String) async -> Bool,
                             note: (ViewState) -> Void,
                             environmentID: (String) -> String,
                             acceptance: PairingAcceptance,
                             timeouts: PairingTimeouts) async -> (Result<VerifiedPairing, Failure>, Double?) {
        enum Event { case result(PairResult); case accepted(Bool); case expired }
        note(ViewState(phase: .comparing, code: nil, mac: macLabel, error: nil))
        return await withTaskCancellationHandler(operation: {
            await withThrowingTaskGroup(of: Event.self) { group in
                group.addTask { .result(try await channel.readResult(deadline: timeouts.read)) }
                group.addTask { .accepted(await decide(code, macLabel)) }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeouts.overall * 1_000_000_000))
                    return .expired
                }
                var decided: Bool?
                do {
                    while let event = try await group.next() {
                        switch event {
                        case .accepted(let yes):
                            decided = yes
                            guard yes else {
                                channel.close()
                                group.cancelAll()
                                return (.failure(.denied), nil)
                            }
                            // The Mac may trust this device from here, even if
                            // its answer never reaches us.
                            acceptance.markAccepted()
                            do {
                                try await channel.sendCompareAnswer(PairCompareAnswer(accepted: true))
                            } catch is CancellationError {
                                channel.close()
                                group.cancelAll()
                                return (.failure(.cancelled), nil)
                            } catch {
                                // Keep the held read (see above): a refusal or
                                // grant the host already sent still counts.
                                continue
                            }
                        case .result(let result):
                            channel.close()
                            group.cancelAll()
                            let hint: Double? = (!result.ok && result.reason == "busy") ? result.retryAfter : nil
                            return (process(link: link, channel: channel, key: key,
                                            result: result, decided: decided,
                                            environmentID: environmentID), hint)
                        case .expired:
                            channel.close()
                            group.cancelAll()
                            return (.failure(acceptance.didAccept ? .unconfirmed : .timeout), nil)
                        }
                    }
                } catch is CancellationError {
                    channel.close()
                    group.cancelAll()
                    return (.failure(.cancelled), nil)
                } catch {
                    channel.close()
                    group.cancelAll()
                    if Task.isCancelled { return (.failure(.cancelled), nil) }
                    // Lost after Codes Match: the Mac may have trusted this
                    // device and kept no confirmation here.
                    if acceptance.didAccept { return (.failure(.unconfirmed), nil) }
                    if error is PairingTimeoutError { return (.failure(.timeout), nil) }
                    return (.failure(.unverifiedPeer), nil)
                }
                if Task.isCancelled { return (.failure(.cancelled), nil) }
                return (.failure(acceptance.didAccept ? .unconfirmed : .timeout), nil)
            }
        }, onCancel: {
            channel.close()
        })
    }

    /// One held kind 20, processed with upstream `afterComparison` semantics.
    /// `decided` is the person's answer when it arrived before the result
    /// (nil when the host answered first). Immediate refusals surface their
    /// reason, including a host-side decline; an `ok` saves only with both
    /// the Mac's comparison and this person's acceptance (`validate`), so a
    /// grant that closed without asking saves nothing.
    private static func process(link: EmbeddedPairLink,
                                channel: any PairingChannel,
                                key: SymmetricKey,
                                result: PairResult,
                                decided: Bool?,
                                environmentID: (String) -> String) -> Result<VerifiedPairing, Failure> {
        if !result.ok {
            if let reason = result.reason, isKnownRefusal(reason) { return .failure(.refused(reason)) }
            return .failure(.refused("refused"))
        }
        switch validate(result: result, key: key, pin: link.fingerprint,
                        deviceFingerprint: channel.deviceFingerprint,
                        localAccepted: decided ?? false) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let checked):
            let macKey = Base64URL.encode(link.fingerprint)
            let mac = PairedMac(peer: link.node, macID: checked.macID, fingerprint: macKey,
                                recognitionKey: checked.recognitionKey, name: checked.name)
            return .success(VerifiedPairing(peer: link.node, appID: checked.macID, macKey: macKey,
                                            environmentID: environmentID(link.node), mac: mac,
                                            deviceDigest: channel.deviceFingerprint))
        }
    }

    /// Thrown by `readResult` when the held kind 20 outlives its deadline.
    /// Any other read failure means the peer is unreachable.
    struct PairingTimeoutError: Error {}


    // MARK: - Safe replies

    /// The safe reply: stable IDs and the public pin only. No identity,
    /// proof, token, secret, handle or login URL. Keys are sorted for
    /// byte-stable output (same ABI shape, deterministic bytes).
    static func safeReply(_ verified: VerifiedPairing) -> String {
        let object: [String: Any] = [
            "ok": true,
            "peer": verified.peer,
            "appId": verified.appID,
            "macKey": verified.macKey,
            "environmentId": verified.environmentID,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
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
        case .duplicate: return "duplicate"
        case .rePairRequired: return "re-pair-required"
        case .unverifiedPeer: return "not-paired"
        case .proofRejected: return "proof-rejected"
        case .denied: return "denied"
        case .timeout: return "timeout"
        case .unconfirmed: return "unconfirmed"
        case .refused(let reason): return isKnownRefusal(reason) ? "refused-\(reason)" : "refused"
        case .cancelled: return "cancelled"
        case .bridgeUnavailable: return "bridge-unavailable"
        case .identityUnavailable: return "identity-unavailable"
        }
    }
}

// MARK: - Attempt channel ownership

/// The attempt's owned channel: set once opened, closed exactly once.
/// Cancellation (or the deadline) that lands before the open finishes
/// closes the late channel on install, so nothing leaks past the attempt.
final class PairingChannelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var channel: (any PairingChannel)?
    private var closed = false

    func set(_ next: any PairingChannel) {
        let late: (any PairingChannel)? = lock.withLock {
            if closed { return next }
            channel = next
            return nil
        }
        late?.close()
    }

    func close() {
        let current: (any PairingChannel)? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            let current = channel
            channel = nil
            return current
        }
        current?.close()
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

// Owns one pairing attempt for the native compare card. The scanner starts
// it; the card answers through `answer(prompt:accepted:)`; `cancel()` ends
// it. The decision continuation is installed atomically with the prompt
// publication and a fresh single-use prompt ID, and only while the attempt
// is still live — so a prompt answer can never be lost, and a stale card (a
// replaced or cancelled attempt) can never answer the current one. The
// decision is cancellable, so the end-to-end deadline and task cancellation
// both end the comparison without a user tap. All state reads are
// lock-guarded and carry no secrets. The prompt ID never leaves native code:
// the T2 compare screen reads it through `currentPrompt()` and answers
// through `answer(prompt:accepted:)`; the legacy `answer(_:)` (no ID) stays
// for the idle Expo surface only and is ignored by the native screen.
//
// Fencing: persistence and UI success go through the module's single
// serialized boundary, which calls `isCurrent(_:)` before saving and
// `publishOutcome(_:)` after. A stale attempt (cancelled, reset, or
// superseded) can neither save nor flip the card.
final class PairingCoordinator {
    private let lock = NSLock()
    private var state = NetworkPairing.ViewState()
    private var task: Task<Void, Never>?
    private var decision: CheckedContinuation<Bool, Never>?
    /// The single-use prompt ID installed with `decision`. An answer carries
    /// the ID the card showed; anything else (a stale card, a replay, a late
    /// tap after cancel or supersede) is dropped.
    private var promptID: UInt64?
    /// The attempt that installed `promptID`. The ID is bound to this
    /// attempt: the atomic card read exposes both together, and dismissal
    /// carries the attempt, so a replacement cannot mix old digits with a
    /// new ID or dismiss a newer card.
    private var promptAttempt: Int?
    /// Attempts whose terminal outcome already published. A retired attempt
    /// keeps its generation (no bump), so dismissal must reject it
    /// explicitly: a stale or late dismiss never clears a completed result.
    /// Cleared by any revocation or new start; at most one entry is live.
    private var retiredAttempts = Set<Int>()
    /// The peer the live attempt pairs with (`link.node`), for the same-peer
    /// forget rule. Set on start, cleared on cancel.
    private var currentPeer: String?
    private var generation = 0

    func snapshot() -> NetworkPairing.ViewState {
        lock.withLock { state }
    }

    private func setState(_ next: NetworkPairing.ViewState) {
        lock.withLock { state = next }
    }

    /// Whether `attempt` is still the live one. The persistence boundary
    /// calls this before saving.
    func isCurrent(_ attempt: Int) -> Bool {
        lock.withLock { attempt == generation }
    }

    /// The latest attempt number (live or finished). The module settles a
    /// superseded result observer as cancelled when a new start moves past
    /// the attempt the observer belongs to.
    var latestAttempt: Int {
        lock.withLock { generation }
    }

    /// Retires the live attempt's peer without bumping the generation: after
    /// a terminal outcome there is no live attempt, so a later forget of the
    /// same Mac must not cancel a finished card. Retiring also marks the
    /// attempt, so a stale dismissal is rejected instead of clearing the
    /// completed result. No-op unless `attempt` is still current.
    func retirePeer(_ attempt: Int) {
        lock.withLock {
            guard attempt == generation else { return }
            currentPeer = nil
            retiredAttempts.insert(attempt)
        }
    }

    /// Sink for card appearance, guarded by `lock`: installed through
    /// `setCardSinkIfAbsent(_:)` and read in `decide` under the same lock, so
    /// a concurrent `observeCard` racing a card install is defined behavior.
    /// Never called under `lock`, and never retained by the coordinator
    /// beyond the call. The module forwards to the live attempt's observer.
    var cardSink: ((DisplayedCard) -> Void)?

    /// Installs the card-appearance sink once, under the coordinator lock —
    /// the same lock `decide` reads it under. Returns false when a sink is
    /// already installed. The module calls this instead of assigning
    /// `cardSink` directly, so install and read share one lock.
    @discardableResult
    func setCardSinkIfAbsent(_ sink: @escaping (DisplayedCard) -> Void) -> Bool {
        lock.withLock {
            guard cardSink == nil else { return false }
            cardSink = sink
            return true
        }
    }

    /// The card as the person sees it, with the ID that answers it: digits,
    /// label, single-use prompt and originating attempt, read atomically
    /// under one lock. A replacement between two separate reads cannot mix
    /// old digits with a new ID. Nil unless a decision is installed.
    struct DisplayedCard: Equatable {
        var code: String
        var mac: String
        var prompt: UInt64
        var attempt: Int
    }

    /// The live card and its answer ID, atomically. The T2 screen answers
    /// through `answer(prompt:accepted:)` and dismisses through
    /// `cancelIfCurrent(_:)` with this attempt.
    func displayedCard() -> DisplayedCard? {
        lock.withLock {
            guard state.phase == .comparing,
                  let code = state.code,
                  let mac = state.mac,
                  let prompt = promptID,
                  let attempt = promptAttempt else { return nil }
            return DisplayedCard(code: code, mac: mac, prompt: prompt, attempt: attempt)
        }
    }

    /// The prompt ID the live card showed, if a decision is installed.
    /// Native-only: the T2 compare screen reads the card through
    /// `displayedCard()`; this single-field read stays for diagnostics and
    /// tests. It never crosses the Expo boundary.
    func currentPrompt() -> UInt64? {
        lock.withLock { promptID }
    }

    /// The peer the live attempt pairs with, if any. The module cancels the
    /// attempt when a forget names this peer (a forget beats an in-flight
    /// pair). Lock-guarded; read on the module boundary.
    var livePeer: String? {
        lock.withLock { currentPeer }
    }

    /// Publishes the verified outcome to the card. Called only from the
    /// persistence boundary after a current-attempt save decision.
    func publishOutcome(success: Bool, error: String?) {
        lock.withLock {
            state = NetworkPairing.ViewState(
                phase: success ? .succeeded : .failed,
                code: nil, mac: nil, error: success ? nil : error)
        }
    }

    /// The person's answer to the six digits. Late answers (after cancel,
    /// completion, or supersede) find no continuation and are dropped.
    /// Single-use: the installed prompt is consumed, so a replay answers
    /// nothing. Legacy direct answer kept for the offline proof only;
    /// production answers through `answer(prompt:accepted:)`.
    func answer(_ accepted: Bool) {
        let pending: CheckedContinuation<Bool, Never>? = lock.withLock {
            let pending = decision
            decision = nil
            promptID = nil
            promptAttempt = nil
            return pending
        }
        pending?.resume(returning: accepted)
    }

    /// Answers the installed prompt only when `prompt` is the ID the card
    /// showed. A stale ID (an old card answering a replaced attempt, a replay
    /// after cancel) resumes nothing and reports false. Single-use: a
    /// matched prompt is consumed.
    @discardableResult
    func answer(prompt: UInt64, accepted: Bool) -> Bool {
        let pending: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard prompt == promptID else { return nil }
            let pending = decision
            decision = nil
            promptID = nil
            promptAttempt = nil
            return pending
        }
        guard let pending else { return false }
        pending.resume(returning: accepted)
        return true
    }

    /// Ends the attempt: no save, no further callbacks drive state. Bumps the
    /// generation so an in-flight exchange outcome is dropped before it can
    /// persist or flip the card. Task cancellation and the pending decision
    /// resume OUTSIDE the lock: task cancellation can synchronously re-enter
    /// this lock through the decision's cancellation handler, so calling it
    /// under the lock deadlocks.
    func cancel() {
        let (task, pending): (Task<Void, Never>?, CheckedContinuation<Bool, Never>?) = lock.withLock {
            revokeLocked()
        }
        task?.cancel()
        pending?.resume(returning: false)
    }

    /// Dismissal bound to the originating attempt: cancels only when
    /// `attempt` is still live and not retired. A stale dismiss (an old card
    /// closed after replacement, reset or terminal completion) reports false
    /// and changes nothing — it never clears a completed result. The T2
    /// screen dismisses with the attempt its card displayed.
    @discardableResult
    func cancelIfCurrent(_ attempt: Int) -> Bool {
        let displaced: (Task<Void, Never>?, CheckedContinuation<Bool, Never>?)? = lock.withLock {
            guard attempt == generation, !retiredAttempts.contains(attempt) else { return nil }
            return revokeLocked()
        }
        guard let displaced else { return false }
        displaced.0?.cancel()
        displaced.1?.resume(returning: false)
        return true
    }

    /// Revokes the live attempt under the caller's lock: bumps the
    /// generation, takes the task, decision, prompt and peer out, and clears
    /// retired marks (a bump invalidates every older terminal). The caller
    /// resumes the displaced task and decision outside the lock.
    /// Must be called with `lock` held.
    private func revokeLocked() -> (Task<Void, Never>?, CheckedContinuation<Bool, Never>?) {
        generation += 1
        let running = task
        task = nil
        let waiting = decision
        decision = nil
        promptID = nil
        promptAttempt = nil
        currentPeer = nil
        retiredAttempts.removeAll()
        state = NetworkPairing.ViewState(phase: .idle, code: nil, mac: nil, error: nil)
        return (running, waiting)
    }

    /// The cancellable decision behind the card: installs the continuation
    /// with a fresh single-use prompt ID and publishes the prompt in one
    /// critical section, and only while `attempt` is still the live
    /// generation. A task that is already cancelled, or superseded before it
    /// asks, never installs (it resumes at once), and mid-suspension
    /// cancellation resumes `false` — so the end-to-end deadline and task
    /// cancellation both end the comparison without a tap and no suspended
    /// child can wedge the exchange. A successful install pushes the atomic
    /// card to the sink outside the lock, once per install.
    private func decide(code: String, mac: String, attempt: Int) async -> Bool {
        let prompt = UInt64.random(in: UInt64.min...UInt64.max)
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (next: CheckedContinuation<Bool, Never>) in
                let card: DisplayedCard? = lock.withLock { () -> DisplayedCard? in
                    if Task.isCancelled { return nil }
                    guard attempt == generation else { return nil }
                    decision = next
                    promptID = prompt
                    promptAttempt = attempt
                    retiredAttempts.remove(attempt)
                    state = NetworkPairing.ViewState(phase: .comparing, code: code, mac: mac, error: nil)
                    return DisplayedCard(code: code, mac: mac, prompt: prompt, attempt: attempt)
                }
                if let card {
                    // Outside the state lock: the sink must not call back
                    // into the coordinator synchronously.
                    let sink: ((DisplayedCard) -> Void)? = lock.withLock { cardSink }
                    sink?(card)
                } else {
                    next.resume(returning: false)
                }
            }
        }, onCancel: {
            _ = answer(prompt: prompt, accepted: false)
        })
    }

    /// Starts one attempt. A running attempt is cancelled first. Cancel-old,
    /// the generation bump, the state publish and the task registration run
    /// in one critical section; the displaced task's cancellation and pending
    /// decision resume outside it. The link secret is the caller's to wipe;
    /// `onVerified` runs with the outcome and persists only on success,
    /// fenced by `isCurrent(_:)`. `open` receives the attempt number so the
    /// pairing open can refuse to mint a key for a superseded attempt.
    @discardableResult
    func start(link: EmbeddedPairLink,
               selectedPeer: String?,
               existing: [PairedMac],
               saved: NetworkPairing.Failure? = nil,
               environmentID: @escaping (String) -> String,
               deviceName: String,
               deviceModel: String?,
               macLabel: String,
               open: @escaping (EmbeddedPairLink, Int) async throws -> (any PairingChannel)?,
               timeouts: PairingTimeouts = .production,
               retriesLeft: Int = 1,
               onVerified: @escaping (Result<VerifiedPairing, NetworkPairing.Failure>, Int) -> Void) -> Int {
        let (displacedTask, displacedDecision, attempt): (Task<Void, Never>?, CheckedContinuation<Bool, Never>?, Int) = lock.withLock {
            let displaced = (task, decision)
            task = nil
            decision = nil
            promptID = nil
            promptAttempt = nil
            retiredAttempts.removeAll()
            generation += 1
            let attempt = generation
            currentPeer = link.node
            state = NetworkPairing.ViewState(phase: .waiting, code: nil, mac: nil, error: nil)
            let nextTask = Task { [weak self, attempt] in
                guard let self else { return }
                var owned = link
                defer { EmbeddedPairLink.wipe(&owned.secret) }
                let outcome = await NetworkPairing.run(
                    link: owned, selectedPeer: selectedPeer, existing: existing, saved: saved,
                    environmentID: environmentID, deviceName: deviceName, deviceModel: deviceModel,
                    macLabel: macLabel,
                    open: { [weak self] callerLink in
                        guard self != nil else { throw DialError.cancelled }
                        return try await open(callerLink, attempt)
                    },
                    decide: { [weak self] code, mac in
                        guard let self else { return false }
                        return await self.decide(code: code, mac: mac, attempt: attempt)
                    },
                    note: { [weak self] _ in
                        guard let self, self.isCurrent(attempt) else { return }
                    },
                    timeouts: timeouts, retriesLeft: retriesLeft)
                guard self.isCurrent(attempt) else { return }
                onVerified(outcome, attempt)
            }
            task = nextTask
            return (displaced.0, displaced.1, attempt)
        }
        displacedTask?.cancel()
        displacedDecision?.resume(returning: false)
        return attempt
    }

    /// Legacy opener without attempt binding (offline proof and any caller
    /// that opens its own channel): the Task body still gates every note and
    /// the verified publish on the captured attempt. Production passes the
    /// attempt-aware form above so the pairing open can gate key creation.
    @discardableResult
    func start(link: EmbeddedPairLink,
               selectedPeer: String?,
               existing: [PairedMac],
               environmentID: @escaping (String) -> String,
               deviceName: String,
               deviceModel: String?,
               macLabel: String,
               open: @escaping (EmbeddedPairLink) async throws -> (any PairingChannel)?,
               timeouts: PairingTimeouts = .production,
               retriesLeft: Int = 1,
               onVerified: @escaping (Result<VerifiedPairing, NetworkPairing.Failure>, Int) -> Void) -> Int {
        start(link: link, selectedPeer: selectedPeer, existing: existing,
              environmentID: environmentID, deviceName: deviceName, deviceModel: deviceModel,
              macLabel: macLabel,
              open: { link, _ in try await open(link) },
              timeouts: timeouts, retriesLeft: retriesLeft, onVerified: onVerified)
    }
}
