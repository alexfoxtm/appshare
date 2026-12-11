import Combine
import Foundation

// AppShare Apple pairing scanner state (T2 round 3/3), on the exact base
// 2a4d3b58 with the frozen T1 R2 contract at
// 666d2897fbf29993a311d0fdaa4f1b9e336aa9db as reference only.
//
// T1 R2 is frozen and under review: this file never edits T1 source, never
// wires actual pairing, and still compiles against the current base — its
// only T1 import is `EmbeddedPairLink`. The narrow control below mirrors
// T1 R2's `displayedCard()` / `answerCard(prompt:)` / `dismissCard(_:)` /
// resolve-once `onResult` vocabulary field for field
// (`PairingScannerCard` mirrors `DisplayedCard`), so a later round can bind
// it atomically once T1 review lands. Until then the fixture's fake is
// the only binder: a grounded, disposable overlay that proves the model
// against the contract without touching the module.
//
// Verified against T1 R2 (no per-state push exists there): the only
// observation T1 R2 offers is the resolve-once terminal `onResult`
// (`AppShareNetworkModule.resultObservers`, settled on terminal/supersede).
// There is no waiting→comparing or card-publication callback. So the model
// REQUIRES push from its own narrow injection interface
// (`PairingScannerControl.observe`, per-attempt notify) instead of polling:
// the screen subscribes on present and unsubscribes on revoke; `refresh()`
// stays only as the initial read and the test seam, never a timer.
//
// Secrets: the held link's secret lives in one native `Data`, wiped in
// place (`resetBytes` on the held buffer, no copy) on take, revoke,
// terminal outcome and `deinit`. It never enters the safe result, a log, or
// a string. Logs and the result carry the peer node at most.
//
// Apache origination: the screen/compare copy in the sibling view file is
// ported from AppShare's Apache-2.0 sources at
// 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02 (see that file's header); the
// module README "Upstream attribution" list does not name those sources yet
// — packaging-notice gap recorded in the round-2 receipt, owner-held.

// MARK: - Before-camera guards (Route A off switch + TCC description)

// The Route A off switch lives in T2, not T1: `AppSharePairingEnabled`, an
// Info.plist boolean. Absent (or not a boolean) means OFF: the screen must
// fail before constructing, probing or requesting the camera. Same for a
// missing `NSCameraUsageDescription`: mounting the camera without it aborts
// at TCC, so the gate fails closed first.
enum PairingAvailability {
    static let switchKey = "AppSharePairingEnabled"
    static let cameraUsageKey = "NSCameraUsageDescription"

    static func isEnabled(in bundle: Bundle = .main) -> Bool {
        bundle.object(forInfoDictionaryKey: switchKey) as? Bool ?? false
    }

    static func cameraConfigured(in bundle: Bundle = .main) -> Bool {
        guard let text = bundle.object(forInfoDictionaryKey: cameraUsageKey) as? String else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Immutable prompt snapshot

/// The card as the person sees it, with the ID that answers it and the
/// attempt that owns it: digits, label, single-use prompt and originating
/// attempt, supplied by ONE native closure (`PairingScannerControl.card`).
/// Field-for-field the shape of T1 R2's
/// `PairingCoordinator.DisplayedCard`, defined here so this file compiles
/// against the current base where that type does not exist yet. A
/// replacement between two separate reads cannot mix old digits with a new
/// ID: there is only one read. Buttons capture `prompt`/`attempt` from the
/// rendered value, so a stale render answers and dismisses nothing.
struct PairingScannerCard: Equatable {
    var code: String
    var mac: String
    var prompt: UInt64
    var attempt: Int
}

/// The terminal outcome vocabulary the resolve-once observer settles with:
/// success, or a safe code. Mirrors what T1 R2's `onResult` delivers (the
/// safe envelope or a safe code); the model keeps only success + code.
struct PairingScannerOutcome: Equatable {
    var succeeded: Bool
    var error: String?
}

// MARK: - Narrow injection interface

/// Push-subscription token. Cancelling is idempotent; releasing the token
/// unsubscribes. The model holds one token per presentation and drops it on
/// revoke, so late notifications for a closed presentation cannot fire.
final class PairingScannerObservation {
    private let lock = NSLock()
    private var cancelLocked: (() -> Void)?

    init(_ cancel: @escaping () -> Void) {
        cancelLocked = cancel
    }

    func cancel() {
        let pending = lock.withLock { () -> (() -> Void)? in
            let pending = cancelLocked
            cancelLocked = nil
            return pending
        }
        pending?()
    }

    deinit { cancel() }
}

/// The live attempt's card/answer/dismiss/observe surface, in one narrow
/// struct so the model never reaches past the coordinator. Ships `.idle`
/// (no live attempt, no push). Round 3 binds the closures to the module
/// (`currentCard()` / `answerCard(prompt:accepted:)` /
/// `dismissCard(attempt:)` + the future per-attempt push); there is
/// deliberately no unscoped answer and no no-arg cancel anywhere here.
struct PairingScannerControl {
    /// The atomic card read. Nil unless a decision is installed.
    var card: () -> PairingScannerCard?
    /// Answers through the single-use prompt ID. Stale/replay IDs report
    /// false and resume nothing.
    var answer: (UInt64, Bool) -> Bool
    /// Dismissal bound to the originating attempt. A stale attempt reports
    /// false and changes nothing.
    var dismiss: (Int) -> Bool
    /// The terminal outcome, if settled (resolve-once observer vocabulary).
    var outcome: () -> PairingScannerOutcome?
    /// Per-attempt push: invokes `notify` with the originating attempt on
    /// every state change. Nil when the binder has no feed yet.
    var observe: (@escaping (Int?) -> Void) -> PairingScannerObservation?

    static var idle: Self {
        Self(card: { nil },
             answer: { _, _ in false },
             dismiss: { _ in false },
             outcome: { nil },
             observe: { _ in nil })
    }
}

/// The scanner + compare state the native screen renders. Strings only, so
/// a future native event can carry it verbatim. `code` is the six-digit
/// comparison the Mac shows openly too (UI text, not a secret); there is no
/// secret, token, URL or key material anywhere in this struct.
struct PairingScannerResult: Equatable {
    /// `idle` / `unavailable` / `unconfigured` / `listening` / `recognized` /
    /// `waiting` / `comparing` / `failed` / `succeeded`.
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
/// model until `consumeLink()`, revoke, or a terminal outcome wipes it.
/// Anything after the first acceptance, or outside `listening`, is
/// `.ignored`: late scans can neither replace the held peer nor reset the
/// phase.
enum PairingScannerIngest: Equatable {
    case recognized(peer: String)
    case notPairingCode
    case ignored
}

/// Per-presentation events, in order. The fixture asserts on these: exactly
/// one `listening` per accepted presentation, exactly one `revoked` per
/// dismiss, nothing for a closed presentation.
enum PairingPresentationEvent: Equatable {
    case listening(presentation: Int)
    case revoked(presentation: Int, attempt: Int?)
}

/// The T2 scanner state machine. Main-thread confined (the screen owns it on
/// the main actor; the offline proof drives it single-threaded).
final class AppSharePairingScannerModel: ObservableObject {
    /// Published for the SwiftUI screen; the proof reads it directly.
    @Published private(set) var result = PairingScannerResult(phase: "idle", peer: nil, mac: nil, code: nil, error: nil)

    private let control: PairingScannerControl
    private let availability: () -> Bool
    private let cameraConfigured: () -> Bool

    /// The recognized link, held natively between scan and take/revoke.
    /// `Data`, never a string; wiped in place at every exit.
    private var held: EmbeddedPairLink?
    /// The immutable card the screen rendered. Answers and the dismiss
    /// carry this value's prompt/attempt — never whatever is current at tap
    /// time — so a stale render (superseded, terminal, or revoked attempt)
    /// drives nothing.
    private var shownCard: PairingScannerCard?
    /// The prompt the person's answer left through, if the shown card is
    /// still the one that was answered. Scoped to the displayed prompt: a
    /// new card (different prompt) clears it, so the waiting row belongs to
    /// the card on screen. Cleared on terminal, revoke and present.
    @Published private(set) var answeredPrompt: UInt64?
    /// The exact native attempt the presentation owns, stored at start —
    /// including before any prompt exists. Injection seam for the future
    /// wiring (`startNativePairing` returns it); the fixture binds it
    /// directly. The revoke carries this attempt when no card is shown yet,
    /// so a pre-prompt attempt is never stranded by a dismiss.
    private(set) var ownedAttempt: Int?
    private var invalidShown = false
    /// The live presentation id. 0 means no live presentation: every late
    /// scan, permission reply, observation notify and second dismiss finds
    /// nothing to act on. Ids are monotonic across re-presents, so a late
    /// callback for a closed presentation can never match a newer one.
    private(set) var presentationID = 0
    private var nextPresentation = 0
    private var observation: PairingScannerObservation?
    private(set) var events: [PairingPresentationEvent] = []

    init(control: PairingScannerControl = .idle,
         isPairingEnabled: @escaping () -> Bool = { PairingAvailability.isEnabled() },
         isCameraConfigured: @escaping () -> Bool = { PairingAvailability.cameraConfigured() }) {
        self.control = control
        self.availability = isPairingEnabled
        self.cameraConfigured = isCameraConfigured
    }

    deinit {
        wipeHeld()
        observation?.cancel()
    }

    var isLive: Bool { presentationID != 0 }

    /// The immutable card the compare view renders: the shown card, only
    /// while the result is the comparing card. The view passes this value's
    /// prompt/attempt back into `answer(prompt:accepted:)`; a newer render
    /// replaces it wholesale, so stale buttons keep their own token.
    var renderCard: PairingScannerCard? {
        guard isLive, result.phase == "comparing" else { return nil }
        return shownCard
    }

    // MARK: - Presentation (per-presentation listen/revoke)

    /// Presents the screen: emits `.listening` and subscribes to the
    /// per-attempt push feed. Fails closed before any camera work when the
    /// off switch is absent/false (`.unavailable`) or the TCC description is
    /// missing (`.unconfigured`): the view must check `result.phase` before
    /// constructing, probing or requesting the camera. Re-presenting
    /// revokes the previous presentation first; every path is idempotent.
    func present() {
        if isLive { dismiss() }
        guard availability() else {
            wipeHeld()
            shownCard = nil
            ownedAttempt = nil
            answeredPrompt = nil
            invalidShown = false
            result = PairingScannerResult(phase: "unavailable", peer: nil, mac: nil, code: nil, error: "pairing-unavailable")
            return
        }
        guard cameraConfigured() else {
            wipeHeld()
            shownCard = nil
            ownedAttempt = nil
            answeredPrompt = nil
            invalidShown = false
            result = PairingScannerResult(phase: "unconfigured", peer: nil, mac: nil, code: nil, error: "camera-unconfigured")
            return
        }
        nextPresentation += 1
        presentationID = nextPresentation
        let id = presentationID
        observation = control.observe { [weak self] _ in self?.pushed(id: id) }
        // A fresh presentation starts card-less: the re-present revoke ended
        // the previous attempt (T1 clears its decision synchronously), and
        // any still-published card belongs to that dead attempt. The push
        // feed republishes whatever is actually live.
        shownCard = nil
        ownedAttempt = nil
        answeredPrompt = nil
        result = PairingScannerResult(phase: "listening", peer: nil, mac: nil, code: nil, error: nil)
        invalidShown = false
        events.append(.listening(presentation: id))
        refresh()
    }

    /// Dismisses the live presentation once. Wipes any held secret, drops
    /// the shown card, and ends the owned attempt through the attempt-scoped
    /// dismiss — never a no-arg cancel. The attempt is the started one when
    /// a start was stored, else the shown card's; with neither (listening /
    /// recognized, nothing started) there is no control call at all. Late
    /// or repeated dismisses find no live presentation and change nothing;
    /// the control is invoked at most once per presentation even if it
    /// reports false.
    func dismiss() {
        dismiss(presentation: presentationID)
    }

    /// Dismisses only the named presentation. A delayed view-A teardown
    /// that lands after view B re-presented names A's id, which no longer
    /// matches: it changes nothing — B's attempt is never dismissed or
    /// cancelled by A's teardown. A reused view that already dismissed also
    /// finds nothing live.
    func dismiss(presentation: Int) {
        guard isLive, presentation == presentationID else { return }
        let id = presentationID
        presentationID = 0
        observation?.cancel()
        observation = nil
        let attempt = ownedAttempt ?? shownCard?.attempt
        wipeHeld()
        shownCard = nil
        ownedAttempt = nil
        answeredPrompt = nil
        invalidShown = false
        if let attempt {
            _ = control.dismiss(attempt)
        }
        result = PairingScannerResult(phase: "idle", peer: nil, mac: nil, code: nil, error: nil)
        events.append(.revoked(presentation: id, attempt: attempt))
    }

    /// Stores the exact native attempt the presentation started, before any
    /// prompt exists. Injection seam at this boundary: the future wiring
    /// calls it with `startNativePairing`'s return value; the fixture binds
    /// it directly. Ignored when no presentation is live. The revoke then
    /// carries this attempt even while the card is still pre-prompt.
    func noteStartedAttempt(_ attempt: Int) {
        guard isLive else { return }
        ownedAttempt = attempt
        if result.phase == "listening" || result.phase == "recognized" {
            result = PairingScannerResult(phase: "waiting", peer: result.peer,
                                          mac: nil, code: nil, error: nil)
        }
    }

    // MARK: - Camera-independent intake

    /// One string from the native QR parse path. Accepted only while the
    /// live presentation is `listening`: the first accepted scan wins and
    /// every later payload — a second code in view, a late delegate callback
    /// after recognition or revoke — is `.ignored` with no state change and
    /// nothing stored. Real parsing, kept in this module:
    /// `EmbeddedPairLink.parse` decides; anything else is a transient "not
    /// a code" with no state change and nothing stored.
    @discardableResult
    func ingest(_ payload: String) -> PairingScannerIngest {
        guard isLive, result.phase == "listening" else { return .ignored }
        guard let link = EmbeddedPairLink.parse(payload) else {
            invalidShown = true
            return .notPairingCode
        }
        wipeHeld()
        held = link
        invalidShown = false
        // Fail-closed: recognizing a code arms the recognized card only.
        // No attempt starts here (no Expo entrypoint, no activation); the
        // person can only dismiss.
        result = PairingScannerResult(phase: "recognized", peer: link.node, mac: nil, code: nil, error: nil)
        return .recognized(peer: link.node)
    }

    /// Whether the "not an AppShare code" caption should show. Cleared on
    /// the next successful parse, present, or dismiss.
    var showsInvalidCode: Bool { invalidShown }

    /// Single-use take of the recognized link for the future activation
    /// seam. Clears (and does not wipe the returned copy's bytes — the
    /// caller owns wiping, as `startNativePairing` does in `defer`).
    /// Deliberately does NOT re-arm intake: from the first acceptance
    /// through settlement the presentation is non-listening, so a queued
    /// second code from the same callback batch is `.ignored`. Intake
    /// re-arms only on an explicit retry (`present()`).
    /// Nothing calls this yet: the held link only ever leaves via wipe.
    func consumeLink() -> EmbeddedPairLink? {
        let link = held
        held = nil
        return link
    }

    // MARK: - Attempt-bound card (push-driven)

    /// The model's half of the push contract: invoked by the observation
    /// feed. A notify for a revoked presentation is ignored outright; a
    /// live one re-reads the atomic card. The screen also calls this once
    /// after present as the initial read — never on a timer, never as a
    /// polling loop.
    func pushed(id: Int) {
        guard id == presentationID, isLive else { return }
        refresh()
    }

    /// One atomic card read. A published card replaces the shown one
    /// wholesale (immutable swap — buttons rendered earlier keep their own
    /// token); the answer-sent mark follows the displayed prompt, so a new
    /// card (different prompt) clears it and its waiting row. A settled
    /// outcome surfaces the safe terminal and wipes. No card and no outcome
    /// keeps the current card when an attempt is owned (the answer is away
    /// and the host has not settled yet, or the start is pre-prompt); with
    /// no owned attempt the previous scanner card simply stays.
    /// A torn read is impossible by construction: digits, mac, prompt and
    /// attempt arrive in the single `card()` value.
    func refresh() {
        guard isLive else { return }
        if let card = control.card() {
            // Owned-attempt filter (scanner V3): a foreign card (a replaced
            // attempt's push racing this presentation) is ignored outright —
            // it can neither swap the shown digits nor clear the answer mark.
            // With no owned attempt yet (pre-start), any card is accepted.
            if let owned = ownedAttempt, card.attempt != owned {
                if let outcome = control.outcome() {
                    wipeHeld()
                    shownCard = nil
                    ownedAttempt = nil
                    answeredPrompt = nil
                    invalidShown = false
                    result = PairingScannerResult(phase: outcome.succeeded ? "succeeded" : "failed",
                                                  peer: nil, mac: nil, code: nil, error: outcome.error)
                }
                return
            }
            if shownCard?.prompt != card.prompt { answeredPrompt = nil }
            shownCard = card
            invalidShown = false
            result = PairingScannerResult(phase: "comparing", peer: result.peer,
                                          mac: card.mac, code: card.code, error: nil)
        } else if let outcome = control.outcome() {
            wipeHeld()
            shownCard = nil
            ownedAttempt = nil
            answeredPrompt = nil
            invalidShown = false
            result = PairingScannerResult(phase: outcome.succeeded ? "succeeded" : "failed",
                                          peer: nil, mac: nil, code: nil, error: outcome.error)
        } else if ownedAttempt != nil, result.phase == "listening" || result.phase == "recognized" {
            result = PairingScannerResult(phase: "waiting", peer: result.peer,
                                          mac: nil, code: nil, error: nil)
        }
    }

    /// Answers through the exact single-use prompt ID passed in — the
    /// screen passes the rendered card's token, captured at render time.
    /// Anything but the shown card's prompt, or no shown card at all
    /// (disabled: cancelled, terminal, superseded), reports false and makes
    /// no control call. A landed answer marks the displayed prompt sent
    /// (the waiting row); a newer card clears the mark. Never the legacy
    /// unscoped `answer(_:)`.
    @discardableResult
    func answer(prompt: UInt64, accepted: Bool) -> Bool {
        guard isLive, let shown = shownCard, prompt == shown.prompt else { return false }
        let landed = control.answer(prompt, accepted)
        if landed {
            answeredPrompt = prompt
            refresh()
        }
        return landed
    }

    // MARK: - Private

    /// In-place wipe of the held buffer (no copy): the held secret is
    /// uniquely owned from `parse`, so `resetBytes` zeroes the live bytes
    /// instead of a CoW copy. The QR payload `String` cannot be wiped and
    /// never leaves native code (accepted Route A limitation).
    private func wipeHeld() {
        if held != nil {
            held!.secret.resetBytes(in: 0..<held!.secret.count)
            held = nil
        }
    }
}
