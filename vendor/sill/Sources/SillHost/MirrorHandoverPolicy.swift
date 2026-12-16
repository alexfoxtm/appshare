import Foundation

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
}
