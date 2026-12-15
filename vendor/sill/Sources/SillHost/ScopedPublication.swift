import Foundation
import StreamProtocol

/// Names one live, paired connection and one publication generation. The encoder and socket
/// queues recheck this snapshot, including for work queued before the Mac pressed Stop.
final class ScopedPublication: @unchecked Sendable {
    struct Grant: Equatable, Sendable {
        let generation: UUID
        let recipient: ObjectIdentifier
        let clipboard: Bool
        let microphone: Bool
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
    /// View-only watchers of the live Mirror picture, each mapped to the grant generation it
    /// watches. They never hold the grant: no input, consent, audio, clipboard, settings answer or
    /// field focus reaches them, and the owner's own state is unchanged by their arrival or leave.
    private var spectators: [ObjectIdentifier: UUID] = [:]
    /// The grant whose recipient said `listen` true (kind 204), and that arm's subscription: every format and
    /// packet is stamped with both and goes only while they are current. Cleared with every new or revoked grant.
    private var listening: (generation: UUID, subscription: UUID)?

    var grant: Grant? { lock.withLock { live ? value : nil } }

    func prepare(_ grant: Grant) {
        lock.withLock {
            value = grant
            live = false
            listening = nil
            captureEpoch = nil
            captureInterrupted = false
            mirrorInput = nil
            spectators = [:]
        }
    }

    func contains(_ generation: UUID) -> Bool { lock.withLock { value?.generation == generation } }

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
            if value?.singleWindowID != nil, captureEpoch != nil || captureInterrupted { return false }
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
            if !recoverable || value?.singleWindowID != nil { value = nil; listening = nil; spectators = [:] }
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
            guard live, epoch != nil, captureEpoch == epoch, value?.generation == generation,
                  value?.mirrorDisplay == display else { return false }
            return value?.recipient == recipient || spectators[recipient] == generation
        }
    }

    /// Adds one authenticated viewer to the live Mirror picture as a view-only spectator. It never
    /// becomes the grant's recipient, so the owner's control, consent and per-viewer state stay its
    /// own. False unless the grant is live, is a Mirror, and belongs to someone else.
    @discardableResult
    func addSpectator(_ id: ObjectIdentifier, generation: UUID) -> Bool {
        lock.withLock {
            guard live, let grant = value, grant.generation == generation, grant.mirrorDisplay != nil,
                  grant.recipient != id, captureEpoch != nil, !captureInterrupted else { return false }
            spectators[id] = generation
            return true
        }
    }

    func removeSpectator(_ id: ObjectIdentifier) {
        lock.withLock { spectators[id] = nil }
    }

    func isSpectator(_ id: ObjectIdentifier, generation: UUID? = nil) -> Bool {
        lock.withLock {
            guard let watched = spectators[id] else { return false }
            return generation == nil || watched == generation
        }
    }

    /// Every current spectator, for ending them when their shared picture stops.
    var spectatorIDs: [ObjectIdentifier] { lock.withLock { Array(spectators.keys) } }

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
            guard live, let grant = value else { return false }
            if grant.recipient != recipient {
                // A spectator gets the shared picture and its parameter sets, and the list that
                // carries its view-only Mirror state. Nothing else: no input, audio, clipboard,
                // menu, field focus or settings answer.
                guard spectators[recipient] == grant.generation else { return false }
                guard kind == .frame || kind == .parameterSets || kind == .windowList else { return false }
                return generation == nil || generation == grant.generation
            }
            if grant.singleWindowID != nil {
                return grant.generation == generation && (kind == .frame || kind == .parameterSets || kind == .windowList)
            }
            if grant.mirrorDisplay != nil {
                if kind == .audio { return grant.appAudio && grant.generation == generation && listening?.generation == generation }
                if kind == .scopedFieldFocus { return grant.generation == generation && mirrorInput != nil }
                // The settings answer (kind 16) to a kind-17 change the mirror grant permits.
                if kind == .hostSettings { return grant.generation == generation }
                return grant.generation == generation && (kind == .frame || kind == .parameterSets || kind == .windowList)
            }
            switch kind {
            case .frame, .parameterSets, .windowList, .hostSettings, .macMenu, .scopedFieldEdit, .inlineFieldEdit:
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
    }

    func revokeCurrent() {
        lock.withLock {
            value = nil
            live = false
            listening = nil
            captureEpoch = nil
            captureInterrupted = true
            mirrorInput = nil
            spectators = [:]
        }
    }

    /// The recipient's kind 204 for `generation`: taken only for the live grant that includes the app's
    /// sound. A `listen` true needs a subscription other than the current one; a `listen` false must name the
    /// current one. True when it changed what is heard.
    func setListening(_ on: Bool, generation: UUID, subscription: UUID) -> Bool {
        lock.withLock {
            guard let grant = value, grant.appAudio, grant.generation == generation else { return false }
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
            spectators = [:]
            return true
        }
    }
}

