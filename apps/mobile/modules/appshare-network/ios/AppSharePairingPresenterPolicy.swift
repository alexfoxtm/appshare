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
