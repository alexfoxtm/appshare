import Foundation
import StreamProtocol

/// Names one live, paired connection and one publication generation. The encoder and socket
/// queues recheck this snapshot, including for work queued before the Mac pressed Stop.
final class ScopedPublication: @unchecked Sendable {
    struct Grant: Equatable, Sendable {
        let generation: UUID
        let recipient: ObjectIdentifier
        let clipboard: Bool
        var microphone: Bool
        var mirrorMic: String?
        var mirrorSound: String?
        var control: Bool = false
        /// The approved app's sound (kind 43) to the recipient, while it advertised `Hello.scopedAudio`.
        var appAudio: Bool = false
        /// A verified virtual surface. Ordinary window grants leave this false.
        var verifiedSurface: Bool = false
        /// The display selected for one Mirror capture. Its stream has its own epoch.
        var mirrorDisplay: UInt32? = nil
        /// An immutable Mac-approved picture. No side channels, subscriptions or reselection.
        var singleWindowID: UInt32? = nil

        func permits(_ kind: StreamMessageKind, from client: ObjectIdentifier) -> Bool {
            guard recipient == client else { return false }
            if singleWindowID != nil {
                // A generation 2 exact window whose scoped input is truly available takes
                // kind 8; every other single window stays view-only.
                return kind == .keyframeRequest || (control && kind == .input)
            }
            // A settings change (kind 17) is the recipient's own, as on a whole-host connection:
            // it needs no control, clipboard or microphone grant, and a mirror grant has it too.
            // It never widens the grant: what the viewer sees and controls is this publication's.
            if kind == .changeSettings { return true }
            if mirrorDisplay != nil {
                return kind == .keyframeRequest || (appAudio && kind == .scopedAudioListen)
                    || (kind == .microphone && microphone && mirrorMic != nil)
            }
            switch kind {
            case .input, .fetchMenu, .pressMenuItem, .scopedFieldEdit, .inlineFieldEdit, .scopedDividerDrag, .scopedSlider,
                 .unlockDialog, .scopedSelectDrag:
                return control
            case .clipboard: return clipboard
            case .microphone: return microphone
            case .scopedAudioListen: return appAudio
            case .keyframeRequest, .sessionCheck, .sessionThumbnailPreference: return true
            default: return false
            }
        }
    }

    /// Whether a hello said it plays a one-window share's app sound: `scopedAudio` 1 or later
    /// (`AudioFormat.scopedGeneration`) and AAC-ELD (`AudioCodec.aacELD`, the one codec this host makes).
    /// Literal here so the pure check compiles this file without the protocol's JSON helpers.
    static func playsAudio(scopedAudio: Int?, codecs: [String]?) -> Bool {
        (scopedAudio ?? 0) >= 1 && codecs?.contains("aac-eld") == true
    }

    static func cutsConnection(windowSwitch: Bool, keepConnection: Bool, retainForLock: Bool) -> Bool {
        windowSwitch || !(keepConnection || retainForLock)
    }

    private let lock = NSLock()
    private var value: Grant?
    private var live = false
    private var captureEpoch: UUID?
    private var captureInterrupted = false
    /// Mirror input rotates independently of the display capture and audio subscription.
    private var mirrorInput: String?
    /// View-only captures have no input or audio authority. They can outlive a restart or
    /// withdrawal of the primary stream, but never a global stop.
    struct IndependentMirror: Equatable, Sendable {
        let display: UInt32
        let generation: UUID
        let epoch: UUID
    }
    private var independentMirrors: [ObjectIdentifier: IndependentMirror] = [:]
    /// The grant whose recipient said `listen` true (kind 204), and that arm's subscription: every format and
    /// packet is stamped with both and goes only while they are current. Cleared with every new or revoked grant.
    private var listening: (generation: UUID, subscription: UUID)?

    var grant: Grant? { lock.withLock { live ? value : nil } }

    /// A local approval changes only the named feature for this exact primary capture.
    @discardableResult
    func setMirrorAudio(mic: Bool, request: String?, generation: UUID, epoch: UUID) -> Bool {
        lock.withLock {
            guard live, value?.mirrorDisplay != nil, value?.generation == generation, captureEpoch == epoch else { return false }
            if mic {
                value?.microphone = request != nil
                value?.mirrorMic = request
            } else {
                listening = nil
                value?.appAudio = request != nil
                value?.mirrorSound = request
            }
            return true
        }
    }

    func prepare(_ grant: Grant) {
        lock.withLock {
            independentMirrors[grant.recipient] = nil
            value = grant
            live = false
            listening = nil
            captureEpoch = nil
            captureInterrupted = false
            mirrorInput = nil
        }
    }

    func contains(_ generation: UUID) -> Bool { lock.withLock { value?.generation == generation } }

    /// Whether one shared-window wait (#390) may go to this recipient under this generation: the
    /// exact grant is still reserved for it, live or suspended by a recoverable capture loss. A
    /// revoked grant is gone, so a wait never outlives the share. It carries no picture.
    func allowsWindowWait(to recipient: ObjectIdentifier, generation: UUID) -> Bool {
        lock.withLock { value?.generation == generation && value?.recipient == recipient }
    }

    func activate(_ generation: UUID) -> Bool {
        lock.withLock {
            guard value?.generation == generation, value?.mirrorDisplay == nil, value?.singleWindowID == nil, !captureInterrupted else { return false }
            live = true
            return true
        }
    }

    /// A capture epoch belongs to the already prepared grant. It cannot revive a revoked grant.
    func bindCapture(_ epoch: UUID, generation: UUID) -> Bool {
        lock.withLock {
            guard value?.generation == generation else { return false }
            // A single window may bind again after its capture was suspended (a recoverable loss):
            // only a second capture for the same grant at once is refused.
            if value?.singleWindowID != nil, captureEpoch != nil { return false }
            if captureEpoch != epoch { mirrorInput = nil }
            captureEpoch = epoch
            captureInterrupted = false
            return true
        }
    }

    /// Suspend only this capture. Preserve its explicit audio subscription while no sends are live.
    /// Late losses from a retired capture cannot suspend a replacement capture of the same grant.
    func endCapture(_ epoch: UUID, generation: UUID, recoverable: Bool) -> Bool {
        lock.withLock {
            guard value?.generation == generation, captureEpoch == epoch else { return false }
            captureEpoch = nil
            captureInterrupted = true
            live = false
            mirrorInput = nil
            // A recoverable loss keeps the grant reserved so the same window can be captured
            // again; a confirmed close or a refusal drops it. `grant` still reads nil while
            // suspended, because no sends are live.
            if !recoverable { value = nil; listening = nil }
            return true
        }
    }

    /// Stop delivery for a reserved generation. A generation capture already suspended still counts,
    /// and the grant stays reserved either way.
    func suspendDelivery(_ generation: UUID) -> Bool {
        lock.withLock {
            guard value?.generation == generation else { return false }
            captureEpoch = nil
            captureInterrupted = true
            live = false
            mirrorInput = nil
            return true
        }
    }

    func activateCapture(_ epoch: UUID, generation: UUID) -> Bool {
        lock.withLock {
            guard value?.generation == generation, captureEpoch == epoch, !captureInterrupted else { return false }
            live = true
            return true
        }
    }

    func allowsMirror(display: UInt32, generation: UUID?, epoch: UUID?, to recipient: ObjectIdentifier) -> Bool {
        lock.withLock {
            if let mirror = independentMirrors[recipient] {
                return mirror.display == display && mirror.generation == generation && mirror.epoch == epoch
            }
            return live && epoch != nil && captureEpoch == epoch && value?.generation == generation
                && value?.mirrorDisplay == display && value?.recipient == recipient
        }
    }

    @discardableResult
    func addIndependentMirror(_ id: ObjectIdentifier, display: UInt32, generation: UUID, epoch: UUID) -> Bool {
        lock.withLock {
            guard value?.recipient != id, value?.generation != generation, captureEpoch != epoch,
                  independentMirrors[id] == nil,
                  !independentMirrors.values.contains(where: { $0.generation == generation || $0.epoch == epoch })
            else { return false }
            independentMirrors[id] = IndependentMirror(display: display, generation: generation, epoch: epoch)
            return true
        }
    }

    func removeIndependentMirror(_ id: ObjectIdentifier, generation: UUID? = nil) {
        lock.withLock {
            guard generation == nil || independentMirrors[id]?.generation == generation else { return }
            if let removed = independentMirrors[id], value?.generation == removed.generation, value?.recipient == id {
                // A promoted Mirror's owner grant ends with the capture it was minted for.
                value = nil
                live = false
                listening = nil
                captureEpoch = nil
                captureInterrupted = true
                mirrorInput = nil
            }
            independentMirrors[id] = nil
        }
    }

    /// Gives one running independent Mirror the primary slot without ending its capture:
    /// the owner left and this device keeps its picture. The caller has already retired
    /// the old owner's grant, consent and input scope. False when the capture moved or a
    /// newer grant is already live: a promotion never displaces one.
    @discardableResult
    func promoteIndependentMirror(_ id: ObjectIdentifier, grant: Grant, epoch: UUID) -> Bool {
        lock.withLock {
            guard let mirror = independentMirrors[id], value == nil,
                  mirror.generation == grant.generation, mirror.epoch == epoch,
                  mirror.display == grant.mirrorDisplay else { return false }
            value = grant
            live = true
            captureEpoch = epoch
            captureInterrupted = false
            mirrorInput = nil
            return true
        }
    }

    /// Whether this connection is a promoted independent Mirror: its own capture keeps
    /// sending while it holds the primary grant for the normal owner path.
    func isPromoted(_ id: ObjectIdentifier) -> Bool {
        lock.withLock { independentMirrors[id] != nil && value?.recipient == id }
    }

    func independentMirror(for id: ObjectIdentifier) -> IndependentMirror? {
        lock.withLock { independentMirrors[id] }
    }

    func isIndependentMirror(_ id: ObjectIdentifier, generation: UUID? = nil) -> Bool {
        guard let mirror = independentMirror(for: id) else { return false }
        return generation == nil || mirror.generation == generation
    }

    var independentMirrorIDs: [ObjectIdentifier] { lock.withLock { Array(independentMirrors.keys) } }

    func setMirrorInput(_ enabled: Bool, generation: UUID, epoch: UUID) -> Bool {
        lock.withLock {
            guard live, captureEpoch == epoch, value?.generation == generation,
                  value?.mirrorDisplay != nil else { return false }
            mirrorInput = enabled ? UUID().uuidString.lowercased() : nil
            return true
        }
    }

    func mirrorInputScope(for recipient: ObjectIdentifier, generation: UUID) -> String? {
        lock.withLock {
            guard live, value?.generation == generation, value?.recipient == recipient else { return nil }
            return mirrorInput
        }
    }

    func allows(_ kind: StreamMessageKind, to recipient: ObjectIdentifier, generation: UUID? = nil) -> Bool {
        lock.withLock {
            if let mirror = independentMirrors[recipient] {
                if let grant = value, live, grant.recipient == recipient, grant.generation == generation,
                   grant.mirrorDisplay != nil {
                    // A promoted Mirror keeps its own capture but holds the owner's grant: what
                    // that grant carries (input-adjacent state included) is judged as the primary's.
                    return allowsPrimaryLocked(kind, grant: grant, generation: generation)
                }
                return generation == mirror.generation && (kind == .frame || kind == .parameterSets || kind == .windowList)
            }
            guard live, let grant = value, grant.recipient == recipient else { return false }
            return allowsPrimaryLocked(kind, grant: grant, generation: generation)
        }
    }

    /// Kinds one live primary grant carries. Call with the lock held.
    private func allowsPrimaryLocked(_ kind: StreamMessageKind, grant: Grant, generation: UUID?) -> Bool {
        if grant.singleWindowID != nil {
            return grant.generation == generation && (kind == .frame || kind == .parameterSets || kind == .windowList
                || kind == .captureGeometry || kind == .sharedWindowWait || kind == .textInputFocus)
        }
        if grant.mirrorDisplay != nil {
            if kind == .audio { return grant.appAudio && grant.generation == generation && listening?.generation == generation }
            if kind == .scopedFieldFocus { return grant.generation == generation && mirrorInput != nil }
            // The settings answer (kind 16) to a kind-17 change the mirror grant permits.
            if kind == .hostSettings { return grant.generation == generation }
            return grant.generation == generation && (kind == .frame || kind == .parameterSets || kind == .windowList
                || kind == .captureGeometry || kind == .sharedWindowWait || kind == .textInputFocus)
        }
        switch kind {
        case .frame, .parameterSets, .windowList, .captureGeometry, .sharedWindowWait,
             .hostSettings, .macMenu, .scopedFieldEdit, .inlineFieldEdit, .textInputFocus:
            return grant.generation == generation
        case .sessionCheck, .sessionThumbnail:
            return grant.generation == generation
        case .clipboard:
            return grant.clipboard && grant.generation == generation
        case .scopedFieldFocus, .scopedSlider, .unlockDialog:
            return grant.control && grant.generation == generation
        case .microphone:
            return grant.microphone && grant.generation == generation
        case .audio:
            return grant.appAudio && grant.generation == generation && listening?.generation == generation
        default:
            return false
        }
    }

    func revokeCurrent() {
        lock.withLock {
            value = nil
            live = false
            listening = nil
            captureEpoch = nil
            captureInterrupted = true
            mirrorInput = nil
            independentMirrors = [:]
        }
    }

    /// The recipient's kind 204 for `generation`: taken only for the live grant that includes the app's
    /// sound. A `listen` true needs a subscription other than the current one; a `listen` false must name the
    /// current one. True when it changed what is heard.
    func setListening(_ on: Bool, generation: UUID, subscription: UUID) -> Bool {
        lock.withLock {
            guard let grant = value, grant.appAudio, grant.generation == generation else { return false }
            // A Mirror subscribes only to the arm the Mac approved (setMirrorAudio): a capability in
            // the Hello, or a fresh token, is never an approval.
            if let request = grant.mirrorSound, request != subscription.uuidString.lowercased() { return false }
            if grant.mirrorDisplay != nil, grant.mirrorSound == nil { return false }
            if on {
                guard live, listening?.subscription != subscription else { return false }
                listening = (generation, subscription)
            } else {
                guard let now = listening, now.generation == generation, now.subscription == subscription else { return false }
                listening = nil
            }
            return true
        }
    }

    /// The live grant's current subscription while its recipient listens.
    func subscription(for generation: UUID) -> UUID? {
        lock.withLock {
            guard live, let grant = value, grant.appAudio, grant.generation == generation,
                  let now = listening, now.generation == generation else { return nil }
            return now.subscription
        }
    }

    /// The live grant and subscription while its recipient listens.
    var listeningNow: (generation: UUID, subscription: UUID)? {
        lock.withLock { live && listening?.generation == value?.generation ? listening : nil }
    }

    /// AppShare kind 202: each waiting session's live offer (WindowPickerBroker.liveOffers), set on the main
    /// actor as the broker changes. A list naming window titles goes only while its offer is still here.
    private var offers: [ObjectIdentifier: UUID] = [:]

    func setOffers(_ live: [ObjectIdentifier: UUID]) { lock.withLock { offers = live } }

    func offerIsLive(_ offer: UUID, for session: ObjectIdentifier) -> Bool { lock.withLock { offers[session] == offer } }

    func allowsPickerPreview(_ offer: UUID, to session: ObjectIdentifier, mirrorGeneration: UUID? = nil) -> Bool {
        lock.withLock {
            guard offers[session] == offer else { return false }
            if let mirrorGeneration {
                return live && value?.mirrorDisplay != nil && value?.recipient == session && value?.generation == mirrorGeneration
            }
            return value == nil || value?.recipient == session
        }
    }

    /// The network queue's last word on a window list sent outside a grant (`generation` nil): a list that
    /// names no window (the locked or empty one, a picker without an offer) always goes; one carrying an
    /// offer's titles goes only to the same connection it was made for, at an unlocked Mac, while that
    /// offer is still the session's live one and the session is not revoked.
    func admitsWaitingList(offer: UUID?, to session: ObjectIdentifier, sameConnection: Bool, revoked: Bool,
                           locked: Bool) -> Bool {
        guard sameConnection, !revoked else { return false }
        guard let offer else { return true }
        return !locked && offerIsLive(offer, for: session)
    }

    @discardableResult
    func revoke(_ generation: UUID) -> Bool {
        lock.withLock {
            guard value?.generation == generation else { return false }
            value = nil
            live = false
            listening = nil
            captureEpoch = nil
            captureInterrupted = true
            mirrorInput = nil
            return true
        }
    }
}

