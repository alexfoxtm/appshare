import Foundation
import Security

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/DeviceIdentity.swift
//   (RemoteIdentity lifecycle, read/read-back/add, DeviceKeyPolicy call sites)
// See this module's README for the notice.
//
// This device's remote identity: a P-256 key in the Keychain under tag
// `dev.appshare.ipad.device-key`, readable only while the device is unlocked,
// never synced and never in a backup (`WhenUnlockedThisDeviceOnly`). The key
// is the pin: the certificate is rebuilt at each launch, and the TLS identity
// (`sec_identity_t`) is built from key + certificate together.
//
// Continuity contract (see README "Keychain continuity"): the tag is reused
// only with the matching bundle ID and access group. The group comes from the
// `AppShareDefaultKeychainGroup` Info.plist value and fails closed to
// `unavailable` when absent; DEBUG Secure Enclave paths from upstream are not
// ported (release-only module).
//
// Lifecycle rule, enforced by callers: session dials use `existing()` only
// and never mint a key (F7); the pairing exchange calls `loadOrCreate()` only
// after it holds a live bridge, just before TLS (F5). No Expo import, so the
// simulator-SDK typecheck covers this file.

enum DeviceIdentity {
    /// The established device-identity tag. Do not rename: Macs authorized
    /// this key at pairing time, and a new tag would force re-pairing.
    static let tag = Data("dev.appshare.ipad.device-key".utf8)

    private static let lock = NSLock()
    enum State {
        case present(RemoteIdentity), absent, locked, unavailable
    }

    static func state() -> State {
        lock.withLock {
            let (key, status) = read(tag)
            switch status {
            case .found:
                guard let key, let identity = RemoteIdentity(privateKey: key) else { return .unavailable }
                return .present(identity)
            case .notFound: return .absent
            case .failed(let code): return code == errSecInteractionNotAllowed ? .locked : .unavailable
            }
        }
    }

    struct IdentityError: Error {
        let description: String
    }

    private static var keyGroup: String {
        // An unresolved group deliberately fails closed. Existing keys use the
        // original app ID. See README "Keychain continuity" for the exact
        // inputs the integration must supply.
        Bundle.main.object(forInfoDictionaryKey: "AppShareDefaultKeychainGroup") as? String ?? "unavailable"
    }

    // An unsigned simulator install may have no entitled group at all. Only
    // retry an explicit missing-entitlement response there, and only on the
    // query path. Device builds always stay in the original private group,
    // and creation never retries without a group (F6).
    private static func withKeyGroup(_ query: [String: Any], perform: (CFDictionary) -> OSStatus) -> OSStatus {
        let result = perform(query as CFDictionary)
#if targetEnvironment(simulator)
        if result == errSecMissingEntitlement {
            var simulator = query
            simulator.removeValue(forKey: kSecAttrAccessGroup as String)
            return perform(simulator as CFDictionary)
        }
#endif
        return result
    }

    private static func keyQuery(_ tag: Data) -> [String: Any] {
        [
            kSecClass as String: kSecClassKey,
            kSecAttrAccessGroup as String: keyGroup,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
    }

    /// The identity when this device has a key; nil before the first pairing,
    /// after a restore from a backup (the key does not travel), and while the
    /// Keychain cannot be read (the next call reads it again). Never creates.
    /// Session dials must use this and throw when it is nil.
    static func existing() -> RemoteIdentity? {
        lock.lock(); defer { lock.unlock() }
        guard case (let key?, .found) = read(tag) else { return nil }
        guard let identity = RemoteIdentity(privateKey: key) else { return nil }
        return identity
    }

    /// The identity for the pairing exchange, made now if the Keychain says
    /// this device has none (the first pairing). Call only after holding a
    /// live bridge, just before TLS: a failed attempt must not mint a key.
    /// Any other failed read (device locked, Keychain refusing for a moment)
    /// throws, and never makes a second key under the tag.
    static func loadOrCreate(beforeCreate: () throws -> Void) throws -> RemoteIdentity {
        lock.lock(); defer { lock.unlock() }
        let (stored, answer) = read(tag)
        switch DeviceKeyPolicy.load(answer) {
        case .use:
            guard let stored, let identity = RemoteIdentity(privateKey: stored) else {
                throw IdentityError(description: "the Keychain gave back no usable key")
            }
            return identity
        case .make:
            // A previously locked Keychain may only now have proved the old key absent.
            try beforeCreate()
            let key = try makeKey()
            guard let identity = RemoteIdentity(privateKey: key) else {
                throw IdentityError(description: "the key couldn't make a certificate")
            }
            return identity
        case .fail(let status):
            throw IdentityError(description: "the Keychain didn't answer: \(status)")
        }
    }

    /// True only when the Keychain says, for the tag this build uses, that
    /// there is no key (`errSecItemNotFound`): a restore from a backup, where
    /// the key did not travel. Any other answer is not proof, and clearing
    /// the saved Macs on it would lose pairings the key still serves
    /// (`DeviceKeyPolicy.clearsSavedMacs`). The launch path clears saved Macs
    /// only on this proof.
    static func knownMissing() -> Bool {
        DeviceKeyPolicy.clearsSavedMacs([answer(withKeyGroup(keyQuery(tag)) { SecItemCopyMatching($0, nil) })])
    }

    /// Forgets the key (Forget / reset path).
    static func forget() {
        lock.lock(); defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrAccessGroup as String: keyGroup,
            kSecAttrApplicationTag as String: tag,
        ]
        _ = withKeyGroup(query) { SecItemDelete($0) }
    }

    // MARK: - Keychain primitives (policy call sites)

    /// A Keychain status as DeviceKeyPolicy reads it.
    private static func answer(_ status: OSStatus) -> DeviceKeyPolicy.Answer {
        switch status {
        case errSecSuccess: return .found
        case errSecItemNotFound: return .notFound
        default: return .failed(status)
        }
    }

    /// The key under `tag` and the Keychain's answer.
    private static func read(_ tag: Data) -> (SecKey?, DeviceKeyPolicy.Answer) {
        var query = keyQuery(tag)
        query[kSecReturnRef as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        guard status == errSecSuccess else { return (nil, answer(status)) }
        guard let results = items as? [[String: Any]], results.count == 1, let attributes = results.first,
              let ref = attributes[kSecValueRef as String], CFGetTypeID(ref as CFTypeRef) == SecKeyGetTypeID(),
              attributes[kSecAttrKeySizeInBits as String] as? Int == 256,
              attributes[kSecAttrAccessGroup as String] as? String == keyGroup,
              attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        else { return (nil, .failed(errSecInvalidItemRef)) }
        return ((ref as! SecKey), .found)
    }

    /// Whether the Keychain gives back `key` under the tag, by the query the
    /// next launch makes. A key made now is used only once the Keychain gives
    /// it back: one the next launch would not find would pair this launch
    /// alone, then the launch clears the saved Mac.
    private static func readBack(_ key: SecKey) -> DeviceKeyPolicy.Answer {
        var query = keyQuery(tag)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnRef as String] = true
        var items: CFTypeRef?
        let status = withKeyGroup(query) { SecItemCopyMatching($0, &items) }
        guard status == errSecSuccess else { return answer(status) }
        guard let want = SPKI.fingerprint(of: key) else { return .notFound }
        let keys = ((items as? [AnyObject]) ?? [])
            .filter { CFGetTypeID($0) == SecKeyGetTypeID() }.map { $0 as! SecKey }
        guard keys.count <= 1 else { return .failed(errSecInvalidItemRef) }
        return keys.contains { SPKI.fingerprint(of: $0) == want } ? .found : .notFound
    }

    /// The one explicit add of a key made now that the Keychain did not give back.
    private static func add(_ key: SecKey) -> OSStatus {
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrAccessGroup as String: keyGroup,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueRef as String: key,
        ]
        return withKeyGroup(attributes) { SecItemAdd($0, nil) }
    }

    /// A new key, kept in the Keychain and given back by it
    /// (`DeviceKeyPolicy.made`): the read-back, at most one add, the
    /// read-back again. On failure the key reference is deleted again where
    /// it was kept after all, so it never turns up beside a key a pairing used.
    private static func makeKey() throws -> SecKey {
        let privateAttributes: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrAccessGroup as String: keyGroup,
            kSecAttrApplicationTag as String: tag,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: privateAttributes,
        ]
        var error: Unmanaged<CFError>?
        guard let created = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw IdentityError(description: "no key could be made")
        }
        var added: Int32?
        for _ in 0..<2 {
            switch DeviceKeyPolicy.made(readBack: readBack(created), added: added) {
            case .use: return created
            case .add: added = add(created)
            case .fail(let status):
                SecItemDelete([kSecClass as String: kSecClassKey,
                               kSecValueRef as String: created] as CFDictionary)
                throw IdentityError(description: "the Keychain didn't keep it: \(status)")
            }
        }
        throw IdentityError(description: "the Keychain didn't keep it")
    }
}
