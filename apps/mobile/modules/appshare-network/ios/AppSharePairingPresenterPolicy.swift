import Foundation
import CoreFoundation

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
/// `requestId` is the caller's non-secret handle for this one presentation
/// (required by the production entry, kept so a cancel names exactly it);
/// `copy` is plain localized strings for the known screen keys.
struct AppSharePairingOptions {
    var anchorTag: Int?
    var selectedPeer: String?
    var requestId: String?
    var copy: [String: String] = [:]

    /// A non-secret UI handle: 1...96 bytes of `[A-Za-z0-9_-]`, the same
    /// shape as the anchor mount token and the Home request ID. It never
    /// carries QR content, digits, a route or a secret.
    static func isToken(_ value: String) -> Bool {
        (1...96).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == 45 || $0 == 95
        }
    }

    /// Strict: nil input (zero-argument invocation) is valid and means
    /// defaults. A present `selectedPeer` must be a well-formed node string;
    /// a present-but-malformed value rejects the whole call instead of
    /// silently dropping the caller's peer constraint. The same holds for
    /// `requestId`, which the production admission also requires. A present
    /// `copy` must be a dictionary; per-key values coerce (strings kept, the
    /// rest ignored) and unknown keys ride along for the presenter to ignore.
    static func parse(_ raw: [String: Any]?) -> AppSharePairingOptions? {
        var out = AppSharePairingOptions()
        if let value = raw?["anchorTag"] {
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let tag = Int32(exactly: number.doubleValue), tag > 0 else { return nil }
            // Fabric tags are positive int32_t values.
            out.anchorTag = Int(tag)
        }
        if let keyed = raw, keyed.keys.contains("selectedPeer") {
            guard let peer = keyed["selectedPeer"] as? String,
                  (1...128).contains(peer.utf8.count),
                  peer.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
            out.selectedPeer = peer
        }
        if let keyed = raw, keyed.keys.contains("requestId") {
            guard let id = keyed["requestId"] as? String, isToken(id) else { return nil }
            out.requestId = id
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

// Visual attachment and native settlement advance independently. Only an
// attempt-less close may synthesize a reply.
struct PairingPresentationLease {
    enum Visual: Equatable {
        case presenting, appeared, dismissing
        case ended(End)
    }

    enum End: Equatable {
        case detached, callerSceneDisconnected
    }

    var visual = Visual.presenting
    var closing = false
    var attempt: Int?
    var cancellationRequested = false
    var result: String?
    var preAttemptError = "cancelled"
    private var finished = false

    var acceptsInput: Bool { visual == .appeared && !closing && result == nil }

    mutating func finishIfDone() -> String? {
        guard !finished, case .ended = visual else { return nil }
        let reply: String
        if attempt == nil {
            reply = NetworkPairing.safeError(preAttemptError)
        } else {
            guard let result else { return nil }
            reply = result
        }
        finished = true
        return reply
    }
}
