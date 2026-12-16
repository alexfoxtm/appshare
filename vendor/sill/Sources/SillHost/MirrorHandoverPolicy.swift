import Foundation
import StreamProtocol

/// Who takes the Mac's one Mirror slot when the owner is replaced by a newer
/// connection of the same device, or leaves while another paired device mirrors.
/// Identity is the verified pairing key, never a device name.
enum MirrorHandoverPolicy {
    /// What the slot decision may know about one connection.
    struct Viewer {
        let connection: ObjectIdentifier
        /// The verified pairing identity (`route.fingerprint`); nil at the plain door.
        let fingerprint: Data?
        let paired: Bool
        let encrypted: Bool
        let local: Bool
        let mirroring: Bool
        let controlConsent: Bool
        let automaticControl: Bool
        /// When it last asked for anything: the order waiting devices take the slot in.
        let askedAt: Double
    }

    /// Which way the slot is being handed over.
    enum Handover: Equatable {
        /// A newer connection of the same paired device while the older one is still present.
        case sameDeviceReplacement
        /// The owner's connection ended and a waiting Mirror survives it.
        case ownerDeparted
    }

    /// The newer connection replaces the older owner only for the same paired device:
    /// a name, a shared address or a shared Mac never substitutes for the pairing key.
    static func replacesOwner(_ newcomer: Viewer, owner: Viewer) -> Bool {
        newcomer.connection != owner.connection
            && newcomer.mirroring && owner.mirroring
            && newcomer.paired && owner.paired
            && newcomer.fingerprint != nil && newcomer.fingerprint == owner.fingerprint
    }

    /// Stop Control is a mark on one connection. A same-device replacement carries it
    /// because the person's answer was about that device and the old connection was
    /// still there; a normal reconnect after it is gone clears it, and a departing
    /// owner's mark never follows the slot to a survivor.
    static func carriesStopControl(_ handover: Handover) -> Bool {
        handover == .sameDeviceReplacement
    }

    /// The waiting Mirror that takes the owner's place: paired, encrypted, local,
    /// already mirroring, able to be offered control, newest ask first. Guests and
    /// unpaired spectators never move up.
    static func promoted(_ waiting: [Viewer], replacing departed: ObjectIdentifier) -> ObjectIdentifier? {
        waiting
            .filter {
                $0.connection != departed && $0.paired && $0.encrypted && $0.local && $0.mirroring
                    && $0.controlConsent && !$0.automaticControl
            }
            .max { $0.askedAt < $1.askedAt }?
            .connection
    }

    // MARK: The device touched last

    /// At most one takeover per device in this many seconds.
    static let takeoverSpacing: Double = 1

    /// What a watching device's claim is judged by, read when it is judged.
    struct Claim {
        var viewer: Viewer
        /// The generation and display of the exact list this device was last sent.
        var answersList = false
        var controlStopped = true
        var foreground = false
        var unlocked = false
        var accessibility = false
        var captureAllowed = false
        var promptShowing = true
        /// When this pairing identity last took control, and now.
        var tookAt: Double?
        var now: Double = 0
    }

    /// Whether a touch on a watching device moves control to it. Every rule of a normal grant
    /// holds here too; the grant itself is still the ordinary ask that follows the offer.
    static func takes(_ claim: Claim, owner: ObjectIdentifier?) -> Bool {
        guard let owner, claim.viewer.connection != owner else { return false }
        return claim.answersList && mayControl(claim.viewer) && !claim.controlStopped
            && claim.foreground && claim.unlocked && claim.accessibility && claim.captureAllowed
            && !claim.promptShowing
            && (claim.tookAt.map { claim.now - $0 >= takeoverSpacing } ?? true)
    }

    /// Why a live Mirror carries no control offer. A Stop is named to its own connection whoever
    /// owns the slot; `taken` only to a device whose touch could be granted.
    static func hold(_ viewer: Viewer, owner: ObjectIdentifier?, controlStopped: Bool,
                     accessibility: Bool) -> MirrorControlHold? {
        guard viewer.controlConsent, !viewer.automaticControl else { return nil }
        if controlStopped { return .stopped }
        guard let owner, owner != viewer.connection, accessibility, mayControl(viewer) else { return nil }
        return .taken
    }

    private static func mayControl(_ viewer: Viewer) -> Bool {
        viewer.paired && viewer.fingerprint != nil && viewer.encrypted && viewer.local && viewer.mirroring
            && viewer.controlConsent && !viewer.automaticControl
    }
}
