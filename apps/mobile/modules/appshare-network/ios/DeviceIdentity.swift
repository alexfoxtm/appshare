import Foundation
import Security

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/DeviceIdentity.swift
// See this module's README for the notice. This device's remote identity: a
// P-256 key in the Keychain under tag `dev.appshare.ipad.device-key`,
// readable only while the device is unlocked, never synced and never in a
// backup (`WhenUnlockedThisDeviceOnly`). Made at the first pairing; the
// certificate is rebuilt at each launch (the pin is the key).
//
// The tag is reused only in the matching bundle/access group as the native
// implementation: the fork's production bundle IDs are the native apps' own
// (`dev.appshare.ipad`), so after an upgrade the same Keychain entry resolves
// to the device key a Mac already trusts. No saved-Mac migration reads the
// legacy `Sill.savedMacs` list. A pairing is never made with a key the next
// launch would not find.

enum DeviceIdentity {
    /// The established device-identity tag. Do not rename: Macs authorized
    /// this key at pairing time, and a new tag would force re-pairing.
    static let tag = Data("dev.appshare.ipad.device-key".utf8)

    private static let lock = NSLock()
    private static var cached: SecKey?

    struct IdentityError: Error {
        let description: String
    }

    private static var keyGroup: String {
        // An unresolved group fails closed. Existing keys use the original app ID.
        Bundle.main.object(forInfoDictionaryKey: "AppShareDefaultKeychainGroup") as? String ?? "unavailable"
    }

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

    /// The key when this device has one; nil before the first pairing, after a
    /// restore from a backup (the key does not travel), or while the Keychain
    /// cannot be read (the next call reads it again).
    static func existing() -> SecKey? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        var query = keyQuery(tag)
        query[kSecReturnRef as String] = true
        var item: CFTypeRef?
        let status = withKeyGroup(query) { SecItemCopyMatching($0, &item) }
        guard status == errSecSuccess,
              let item, CFGetTypeID(item) == SecKeyGetTypeID() else { return nil }
        cached = (item as! SecKey)
        return cached
    }

    /// The identity, made now if the Keychain says this device has none (the
    /// first pairing). Any other failed read (device locked, Keychain refusing
    /// for a moment) throws and never makes a second key under the tag.
    static func loadOrCreate() throws -> SecKey {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        var query = keyQuery(tag)
        query[kSecReturnRef as String] = true
        var item: CFTypeRef?
        let status = withKeyGroup(query) { SecItemCopyMatching($0, &item) }
        if status == errSecSuccess, let item, CFGetTypeID(item) == SecKeyGetTypeID() {
            cached = (item as! SecKey)
            return cached!
        }
        guard status == errSecItemNotFound else {
            throw IdentityError(description: "the Keychain didn't answer: \(status)")
        }
        let key = try makeKey()
        cached = key
        return key
    }

    /// Forgets the key (Forget / reset path).
    static func forget() {
        lock.lock(); defer { lock.unlock() }
        cached = nil
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrAccessGroup as String: keyGroup,
            kSecAttrApplicationTag as String: tag,
        ]
        _ = withKeyGroup(query) { SecItemDelete($0) }
    }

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
        var created = SecKeyCreateRandomKey(attributes as CFDictionary, &error)
#if targetEnvironment(simulator)
        if created == nil {
            var fallback = attributes
            var fallbackPrivate = privateAttributes
            fallbackPrivate.removeValue(forKey: kSecAttrAccessGroup as String)
            fallback[kSecPrivateKeyAttrs as String] = fallbackPrivate
            error = nil
            created = SecKeyCreateRandomKey(fallback as CFDictionary, &error)
        }
#endif
        guard let key = created else {
            throw IdentityError(description: "no key could be made")
        }
        return key
    }
}
