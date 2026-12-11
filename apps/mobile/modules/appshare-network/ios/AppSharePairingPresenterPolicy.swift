import Foundation

// AppShare Apple pairing presenter policy (T3 round 2/3): the configuration,
// admission and settlement vocabulary the presenter and its offline proof
// share. Foundation only — no Expo, UIKit, SwiftUI or camera — so the exact
// file compiles both in the app (simulator SDK) and in the macOS harness.
//
// - `AppSharePairingPresenterGate`: the Route A gate. Reads
//   `AppSharePairingEnabled` + `NSCameraUsageDescription` from the bundle and
//   nothing else. The flag stays absent in every committed config.
// - `AppSharePairingOptions.parse`: strict admission. A present `selectedPeer`
//   must be a string in the node charset or the whole options object is
//   rejected (a malformed caller-supplied peer is never silently dropped);
//   a present `copy` must be a dictionary (per-key values coerce: strings
//   kept, anything else ignored); unknown copy keys ride along and the
//   presenter ignores them.
// - `PairingPresenterClaim`: one live native presentation per module. The
//   second overlapping `scanAndPair` is rejected (`busy`) before it can read,
//   answer or cancel another attempt. Lock-guarded; safe on any thread.
// - `presenterOutcome(of:)`: decodes the module's safe reply into the
//   model's terminal vocabulary. Only the safe shape is honored; anything
//   else fails closed (`not-paired`).

// MARK: - Gate (configuration only; safe on any thread)

/// The Route A gate, read twice: once synchronously for
/// `isPairingAvailable`, once at the top of `scanAndPair` before any UI or
/// camera exists. No `AVCaptureDevice`, no view, no presentation.
enum AppSharePairingPresenterGate {
    static func isAvailable(in bundle: Bundle = .main) -> Bool {
        PairingAvailability.isEnabled(in: bundle) && PairingAvailability.cameraConfigured(in: bundle)
    }

    /// The gate failure code, matching the model's fail-closed phases.
    static func gateError(in bundle: Bundle = .main) -> String {
        PairingAvailability.isEnabled(in: bundle) ? "camera-unconfigured" : "pairing-unavailable"
    }
}

// MARK: - Options (strict admission)

/// The JS options for `scanAndPair`. `selectedPeer` is the optional expected
/// Mac node (a `wrong-mac` refusal before any byte is sent on mismatch);
/// `copy` is plain localized strings for the known screen keys.
struct AppSharePairingOptions {
    var selectedPeer: String?
    var copy: [String: String] = [:]

    /// Strict: nil input (zero-argument invocation) is valid and means
    /// defaults. A present `selectedPeer` must be a well-formed node string;
    /// a present-but-malformed value rejects the whole call instead of
    /// silently dropping the caller's peer constraint. A present `copy` must
    /// be a dictionary; per-key values coerce (strings kept, the rest
    /// ignored) and unknown keys ride along for the presenter to ignore.
    static func parse(_ raw: [String: Any]?) -> AppSharePairingOptions? {
        var out = AppSharePairingOptions()
        if let keyed = raw, keyed.keys.contains("selectedPeer") {
            guard let peer = keyed["selectedPeer"] as? String,
                  (1...128).contains(peer.utf8.count),
                  peer.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
            out.selectedPeer = peer
        }
        if let keyed = raw, keyed.keys.contains("copy") {
            guard let copy = keyed["copy"] as? [String: Any] else { return nil }
            for (key, value) in copy {
                if let text = value as? String { out.copy[key] = text }
            }
        }
        return out
    }
}

// MARK: - Single-presentation admission (one live presenter per module)

/// Admits at most one live native presentation. `claim()` reports whether
/// this call owns the slot; `release()` frees it. Idempotent release: a
/// double teardown (view dismissal racing a gate failure) frees once and a
/// later claim still succeeds. The module holds one and the presenter
/// releases it on every exit path, so a second overlapping `scanAndPair`
/// resolves `busy` before constructing UI or touching another attempt.
final class PairingPresenterClaim {
    private let lock = NSLock()
    private var held = false

    /// Takes the slot. False when another presentation is live.
    func claim() -> Bool {
        lock.withLock {
            guard !held else { return false }
            held = true
            return true
        }
    }

    /// Frees the slot. Safe to call twice; safe without a prior claim.
    func release() {
        lock.withLock { held = false }
    }

    /// For the offline proof only: whether the slot is currently held.
    var isHeld: Bool {
        lock.withLock { held }
    }
}

// MARK: - Safe-reply decoding (onResult is authoritative)

/// Decodes the module's safe reply into the model's terminal vocabulary.
/// Only the safe shape is honored: `{"ok":true,…}` succeeds, `{"ok":false,
/// "error":<code>}` fails with that code, and anything else fails closed
/// with `not-paired`. Never throws; never touches secrets.
func presenterOutcome(of reply: String) -> PairingScannerOutcome {
    guard let data = reply.data(using: .utf8),
          let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return PairingScannerOutcome(succeeded: false, error: "not-paired")
    }
    if body["ok"] as? Bool == true {
        return PairingScannerOutcome(succeeded: true, error: nil)
    }
    let code = body["error"] as? String ?? "not-paired"
    return PairingScannerOutcome(succeeded: false, error: code)
}

// MARK: - Single-owner settlement (visual teardown vs terminal settlement)

/// The settlement state for one presentation. Foundation-only; the exact
/// unit the presenter delegates to, and the offline harness drives with an
/// injected local driver.
///
/// Visual teardown and terminal settlement are separate responsibilities:
/// dismissal ends the attempt exactly once at the module boundary (the
/// single cancel owner); the promise settles from the authoritative native
/// callback even when it arrives after the screen is gone. A queued saved
/// success still wins — no cancel is fabricated for an already-terminal
/// attempt — and a stale token or a repeated teardown settles nothing.
///
/// Release rules: the busy-slot claim frees at visual dismissal (held busy
/// until actual dismissal); the table retain (the promise owner) drops when
/// settled with no native callback outstanding.
final class PairingPresentationSettlement {
    /// The presenter's token. Every native callback names it; anything else
    /// is a stale modal's delivery and settles nothing.
    let token: Int
    /// The exact attempt this presentation started, stored before any card or
    /// outcome delivery. Card/answer/dismiss paths bind to it.
    private(set) var attempt: Int?
    private(set) var settledReply: String?
    private(set) var visualGone = false
    private(set) var resultReceived = false
    private(set) var cachedReply: String?
    private(set) var cachedOutcome: PairingScannerOutcome?
    /// The view-side control already cancelled the owned attempt once
    /// (model dismissal reaches the boundary before the host teardown). The
    /// recorded boundary answer is reused by the teardown instead of
    /// cancelling the same attempt twice. Nil until the first control call.
    private(set) var controlDismissWon: Bool?

    init(token: Int) {
        self.token = token
    }

    /// Still allowed to read, answer and display. False after dismissal, but
    /// the promise may still be pending the authoritative callback.
    var isLive: Bool { !visualGone }
    var isSettled: Bool { settledReply != nil }
    /// The table retain (the promise owner) may drop: settled with no native
    /// callback outstanding. A dismissed screen awaiting its authoritative
    /// result stays retained.
    var mayReleaseOwner: Bool { isSettled && (attempt == nil || resultReceived) }

    func noteAttempt(_ value: Int) {
        attempt = value
    }

    /// The authoritative native callback. Accepted for the matching token —
    /// including after visual dismissal, and including when the promise
    /// already settled through the dismissal path: arrival is still recorded
    /// so the owner releases. The first reply wins the promise; later ones
    /// are dropped. Returns the reply to resolve when this call settles.
    @discardableResult
    func onResult(reply: String, token: Int) -> String? {
        guard token == self.token else { return nil }
        resultReceived = true
        guard settledReply == nil else { return nil }
        if cachedReply == nil {
            cachedReply = reply
            cachedOutcome = presenterOutcome(of: reply)
        }
        settledReply = cachedReply
        return cachedReply
    }

    /// Records the view-side control's dismissal (model Cancel/Done reaches
    /// the boundary before the host teardown). The teardown reuses the
    /// recorded answer instead of cancelling the same attempt twice.
    func noteControlDismiss(won: Bool) {
        if controlDismissWon == nil {
            controlDismissWon = won
        }
    }

    /// The view's dismissal. `dismissWon` is the boundary's answer for the
    /// owned attempt (true when this dismissal actually ended it);
    /// `hadAttempt` tells whether an attempt existed at all. A lost race —
    /// already terminal, superseded, forgotten — leaves settlement to the
    /// pending authoritative callback and fabricates nothing. A pre-attempt
    /// dismissal is the single scoped terminal. Returns the reply to resolve
    /// now, if any.
    @discardableResult
    func onViewDismiss(dismissWon: Bool, hadAttempt: Bool) -> String? {
        visualGone = true
        guard settledReply == nil else { return nil }
        guard hadAttempt else { return settleCancelled() }
        guard dismissWon else { return nil }
        return settleCancelled()
    }

    /// A closed terminal before any attempt exists (gate failure, no host,
    /// refused presentation). Settles once and marks the visual gone.
    /// Returns the reply to resolve when this call settles.
    @discardableResult
    func onTerminalClosed(reply: String) -> String? {
        visualGone = true
        guard settledReply == nil else { return nil }
        settledReply = reply
        return reply
    }

    private func settleCancelled() -> String {
        let reply = NetworkPairing.safeError("cancelled")
        settledReply = reply
        return reply
    }
}
