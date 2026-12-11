import Combine
import Foundation

// AppShare Apple pairing scanner state (T2 round 1/3), on the T1 R1 seam at
// 61c787a88faeb7256616226a4852d8065ae7709f.
//
// What this is: the narrow native input and safe result contract the future
// native scanner screen drives, and the Round-2 activation seam consumes
// atomically. Scanning parses locally only (`EmbeddedPairLink.parse` stays
// in this module); recognition never starts a pairing attempt in this round
// — there is no `begin` path, no Expo entrypoint, and no JS/TS caller. The
// compare card answers through the single-use prompt ID it was shown
// (`currentPrompt()` / `answer(prompt:accepted:)`); the legacy unscoped
// `answer(_:)` is never used here, and nothing polls on a timer: the screen
// calls `refresh()` on appear, scene-reactivation, and after every answer or
// cancel.
//
// Secrets: the held link's secret lives in one native `Data`, wiped
// (`EmbeddedPairLink.wipe`) on take, cancel, terminal outcome, supersede and
// `deinit`. It never enters the safe result, a log, or a string. Logs and
// the result carry the peer node at most.
//
// T1 owns AppShareNetworkModule.swift / NetworkPairing.swift /
// SessionDialer.swift: this file only reads `NetworkPairing.ViewState`
// (source of truth for the card) and the coordinator through
// `PairingScannerControl`. Round 2 binds that control to the live
// `PairingCoordinator` and calls
// `startNativePairing(link:selectedPeer:)` from the taken link.

/// The live attempt's read/answer/cancel surface, in one narrow struct so
/// the model never reaches past the coordinator. Round 1 ships the `.idle`
/// control (no live attempt exists yet); Round 2 binds the closures to the
/// module's `PairingCoordinator` (`snapshot()` / `currentPrompt()` /
/// `answer(prompt:accepted:)` / `cancel()`).
struct PairingScannerControl {
    var snapshot: () -> NetworkPairing.ViewState
    var currentPrompt: () -> UInt64?
    var answer: (UInt64, Bool) -> Bool
    var cancel: () -> Void

    /// No live attempt: idle snapshot, no prompt, answers land nowhere.
    static var idle: Self {
        Self(snapshot: { NetworkPairing.ViewState() },
             currentPrompt: { nil },
             answer: { _, _ in false },
             cancel: {})
    }
}

/// The scanner + compare state the native screen renders. Strings only, so
/// the future native event can carry it verbatim. `code` is the six-digit
/// comparison the Mac shows openly too (UI text, not a secret); there is no
/// secret, token, URL or key material anywhere in this struct.
struct PairingScannerResult: Equatable {
    /// `idle` / `listening` / `recognized` / `comparing` / `failed` /
    /// `succeeded` — the `ViewState.Phase` raw values plus the two
    /// scanner-local phases.
    var phase: String
    /// The peer node the code names (`link.node`), or the live attempt's
    /// Mac label while comparing. Labels only, never authorization.
    var peer: String?
    var mac: String?
    var code: String?
    /// A safe error code (`NetworkPairing.safeCode` vocabulary), never host
    /// wording and never the secret.
    var error: String?
}

/// One QR intake: the outcome of feeding one scanned string to the model.
/// `.recognized` carries the peer label only; the secret stays inside the
/// model until `consumeLink()`, `cancel()`, or a terminal outcome wipes it.
enum PairingScannerIngest: Equatable {
    case recognized(peer: String)
    case notPairingCode
}

/// The T2 scanner state machine. Main-thread confined (the screen owns it on
/// the main actor; the offline proof drives it single-threaded).
final class AppSharePairingScannerModel: ObservableObject {
    /// Published for the SwiftUI screen; the proof reads it directly.
    @Published private(set) var result = PairingScannerResult(phase: "idle", peer: nil, mac: nil, code: nil, error: nil)

    private var control: PairingScannerControl
    /// The recognized link, held natively between scan and take/cancel.
    /// `Data`, never a string; wiped at every exit.
    private var held: EmbeddedPairLink?
    /// The single-use prompt ID the compare card showed, captured with the
    /// snapshot in `refresh()`. Answers carry this ID — never whatever is
    /// current at tap time — so a tap on a stale card (a superseded or
    /// cancelled attempt) resumes nothing. Cleared on terminal and cancel.
    private var shownPrompt: UInt64?
    private var invalidShown = false

    init(control: PairingScannerControl = .idle) {
        self.control = control
    }

    deinit {
        if var link = held {
            EmbeddedPairLink.wipe(&link.secret)
        }
        held = nil
    }

    // MARK: - Camera-independent intake

    /// The screen started: no attempt exists, so this only arms listening.
    func beginListening() {
        if held != nil { return }
        let live = control.snapshot()
        if live.phase == .comparing || live.phase == .waiting {
            apply(live, peer: result.peer)
        } else {
            result = PairingScannerResult(phase: "listening", peer: nil, mac: nil, code: nil, error: nil)
        }
        invalidShown = false
    }

    /// One string from the native QR parse path. Real parsing, kept in this
    /// module: `EmbeddedPairLink.parse` decides. Anything else is a
    /// transient "not a code" with no state change and nothing stored.
    @discardableResult
    func ingest(_ payload: String) -> PairingScannerIngest {
        guard let link = EmbeddedPairLink.parse(payload) else {
            invalidShown = true
            return .notPairingCode
        }
        if var old = held {
            EmbeddedPairLink.wipe(&old.secret)
        }
        held = link
        invalidShown = false
        // Fail-closed: recognizing a code arms the recognized card only.
        // No attempt starts here (Round 2 binds `consumeLink()` to
        // `startNativePairing`); the person can only cancel/dismiss.
        result = PairingScannerResult(phase: "recognized", peer: link.node, mac: nil, code: nil, error: nil)
        return .recognized(peer: link.node)
    }

    /// Whether the "not an AppShare code" caption should show. Cleared on
    /// the next successful parse, listen start, or cancel.
    var showsInvalidCode: Bool { invalidShown }

    /// Single-use take of the recognized link for the Round-2 activation
    /// seam. Clears (and does not wipe the returned copy's bytes — the
    /// caller owns wiping, as `startNativePairing` does in `defer`).
    /// Round 1 has no caller: the held link only ever leaves via wipe.
    func consumeLink() -> EmbeddedPairLink? {
        let link = held
        held = nil
        if link != nil {
            result = PairingScannerResult(phase: "listening", peer: nil, mac: nil, code: nil, error: nil)
        }
        return link
    }

    // MARK: - Attempt-bound card

    /// Event-driven refresh from the live coordinator: call on appear,
    /// scene-reactivation, and after every answer or cancel. Never on a
    /// timer. A terminal snapshot wipes any held secret (the attempt owns
    /// its copy) and surfaces the safe outcome; a stale snapshot (no live
    /// attempt while a link is held) leaves the recognized card alone.
    func refresh() {
        let live = control.snapshot()
        switch live.phase {
        case .comparing:
            apply(live, peer: result.peer)
        case .failed, .succeeded:
            wipeHeld()
            shownPrompt = nil
            invalidShown = false
            result = PairingScannerResult(phase: live.phase.rawValue, peer: nil, mac: nil, code: nil, error: live.error)
        case .waiting:
            // An attempt opened but no prompt yet: keep the scanner card;
            // the compare card appears with the prompt.
            break
        case .idle:
            // No live attempt. A held link outlives a cancelled attempt
            // only until the person dismisses; an idle screen stays put.
            if held == nil, result.phase != "listening", result.phase != "idle" {
                result = PairingScannerResult(phase: "idle", peer: nil, mac: nil, code: nil, error: nil)
            }
        }
    }

    /// Answers the prompt the card showed, by its single-use ID, captured
    /// in `refresh()`. `false` means stale or disabled (the ID no longer
    /// answers: the attempt was cancelled, completed or superseded) — the
    /// screen changes nothing on `false` except offering cancel. Never the
    /// legacy unscoped `answer(_:)`.
    @discardableResult
    func answerCurrent(_ accepted: Bool) -> Bool {
        guard let prompt = shownPrompt else { return false }
        let landed = control.answer(prompt, accepted)
        if landed {
            shownPrompt = nil
            refresh()
        }
        return landed
    }

    /// Cancel/dismiss: wipes any held secret, drops the shown prompt, and
    /// ends the live attempt.
    /// The attempt's own cancellation drops stale outcomes before they can
    /// save or flip the card (T1 owns that fence).
    func cancel() {
        wipeHeld()
        shownPrompt = nil
        invalidShown = false
        control.cancel()
        result = PairingScannerResult(phase: "idle", peer: nil, mac: nil, code: nil, error: nil)
    }

    // MARK: - Private

    private func apply(_ live: NetworkPairing.ViewState, peer: String?) {
        shownPrompt = control.currentPrompt()
        result = PairingScannerResult(phase: live.phase.rawValue,
                                      peer: peer,
                                      mac: live.mac,
                                      code: live.code,
                                      error: nil)
    }

    private func wipeHeld() {
        if var link = held {
            EmbeddedPairLink.wipe(&link.secret)
        }
        held = nil
    }
}
