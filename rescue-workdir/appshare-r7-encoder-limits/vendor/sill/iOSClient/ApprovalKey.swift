import ApprovalCore
import Foundation
import Security

/// A new Secure Enclave key for sudo approval. Not the TLS device key.
/// Face ID or Touch ID only: `biometryCurrentSet`, no passcode fallback.
enum ApprovalKey {
    static let tagPrefix = "dev.appshare.ios.approval-key."

    static func create(macID: String) -> SecKey? {
        let tag = Data((tagPrefix + macID).utf8)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                            [.privateKeyUsage, .biometryCurrentSet], nil) else { return nil }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tag,
                kSecAttrAccessControl as String: access,
            ] as [String: Any],
        ]
        return SecKeyCreateRandomKey(attributes as CFDictionary, nil)
    }

    static func load(macID: String) -> SecKey? {
        let tag = Data((tagPrefix + macID).utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as! SecKey
    }

    /// X9.63 point wrapped in the P-256 SPKI prefix. Nil when this Mac has no approval key.
    static func spki(macID: String) -> Data? {
        guard let key = load(macID: macID), let pub = SecKeyCopyPublicKey(key),
              let raw = SecKeyCopyExternalRepresentation(pub, nil) as Data?, raw.count == 65 else { return nil }
        return ApprovalPolicy.p256Prefix + raw
    }
}
