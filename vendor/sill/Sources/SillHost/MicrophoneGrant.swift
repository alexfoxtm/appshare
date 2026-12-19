import Foundation

/// The person's microphone trust for a paired phone: one grant per pairing identity, kept in the
/// protected store the pairing already uses (PairedDevice.microphoneGrant, in the trust list). It
/// lasts until the person revokes it or the phone is unpaired; revoking it never unpairs the phone.
///
/// The first `microphone.arm` from a pairing may be answered with `microphone.needs-trust` once.
/// Allow calls `allow`; every later arm reads `.granted` and does not ask again. Deny changes
/// nothing, so the next arm asks again.
enum MicrophoneGrant {
    /// What an arm from this pairing may do.
    enum Trust: Equatable {
        /// The key is not on this Mac's trust list: nothing to grant.
        case notPaired
        /// Paired, no grant yet: one Allow may be asked.
        case needsTrust
        /// Paired and allowed before: arm without asking.
        case granted
    }

    /// The grant for a pairing's stored key pin (PairedDevice.fingerprint). Pairing is the
    /// permission (#488): a device on the trust list is granted, with no second question. The
    /// stored per-device grant is no longer consulted; the one prompt is kept for a future ask
    /// that pairing does not answer.
    static func trust(of fingerprint: String, in devices: [PairedDevice]) -> Trust {
        guard devices.contains(where: { $0.fingerprint == fingerprint }) else { return .notPaired }
        return .granted
    }

    /// The same, for a live session's key (ClientRoute.fingerprint).
    static func trust(of fingerprint: Data, in devices: [PairedDevice]) -> Trust {
        guard devices.contains(where: { $0.fingerprintData == fingerprint }) else { return .notPaired }
        return .granted
    }

    /// Allow: saves the grant in the pairing store first. Nil when saved; otherwise why not, and
    /// nothing changed. The device stays paired.
    @discardableResult
    static func allow(_ fingerprint: String, devices: inout [PairedDevice], store: IdentityStore?) -> String? {
        change(index(of: fingerprint, in: devices), to: true, devices: &devices, store: store)
    }

    @discardableResult
    static func allow(_ fingerprint: Data, devices: inout [PairedDevice], store: IdentityStore?) -> String? {
        change(index(of: fingerprint, in: devices), to: true, devices: &devices, store: store)
    }

    /// Revoke: forgets the grant (the next arm asks once again) without removing the device.
    @discardableResult
    static func revoke(_ fingerprint: String, devices: inout [PairedDevice], store: IdentityStore?) -> String? {
        change(index(of: fingerprint, in: devices), to: nil, devices: &devices, store: store)
    }

    @discardableResult
    static func revoke(_ fingerprint: Data, devices: inout [PairedDevice], store: IdentityStore?) -> String? {
        change(index(of: fingerprint, in: devices), to: nil, devices: &devices, store: store)
    }

    private static func index(of fingerprint: String, in devices: [PairedDevice]) -> Int? {
        devices.firstIndex { $0.fingerprint == fingerprint }
    }

    private static func index(of fingerprint: Data, in devices: [PairedDevice]) -> Int? {
        devices.firstIndex { $0.fingerprintData == fingerprint }
    }

    /// Saves the whole candidate list before publishing it, and only when the store's list is still
    /// this one: a pairing removed or changed meanwhile is never written back by a stale copy. No
    /// missing record is created.
    private static func change(_ index: Int?, to value: Bool?, devices: inout [PairedDevice],
                               store: IdentityStore?) -> String? {
        guard let store else { return "The paired devices store is unavailable." }
        guard let index else { return "The pairing changed. Select the current device." }
        guard devices[index].microphoneGrant != value else { return nil }
        guard let saved = try? store.readPaired(), saved == devices else {
            return "AppShare couldn’t save this permission."
        }
        var next = devices
        next[index].microphoneGrant = value
        do { try store.savePaired(next, createIfMissing: false) } catch {
            return "AppShare couldn’t save this permission."
        }
        devices = next
        return nil
    }
}
