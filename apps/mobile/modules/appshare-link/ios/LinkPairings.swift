import Foundation
import Security

/// One paired Mac. The fingerprint is the base64url SHA-256 of the Mac's
/// P-256 SubjectPublicKeyInfo; the identity is this device's key and
/// certificate, which the Mac saved at pairing.
struct LinkPairingRecord {
    let appId: String
    let peer: String
    let fingerprint: String
    let identity: SecIdentity
}

/// Reads and writes the pairing records. Round 4 ships the reader and an
/// internal `save`; no JavaScript call reaches the writer yet.
enum LinkPairings {
    private static let service = "dev.appshare.link.pairings"

    private struct Stored: Codable {
        let peer: String
        let fingerprint: String
        let identity: String
    }

    static func load(appId: String) -> LinkPairingRecord? {
        var item: CFTypeRef?
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: appId,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let identityData = Data(base64Encoded: stored.identity),
              let identity = identity(from: identityData)
        else { return nil }
        return LinkPairingRecord(
            appId: appId,
            peer: stored.peer,
            fingerprint: stored.fingerprint,
            identity: identity
        )
    }

    /// Internal only: the pairing writer is a later round.
    static func save(_ record: LinkPairingRecord, identityData: Data) throws {
        let stored = Stored(
            peer: record.peer,
            fingerprint: record.fingerprint,
            identity: identityData.base64EncodedString()
        )
        let data = try JSONEncoder().encode(stored)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: record.appId,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            for (key, value) in attributes { add[key] = value }
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
                throw LinkError.storage
            }
        } else if status != errSecSuccess {
            throw LinkError.storage
        }
    }

    private static func identity(from pkcs12: Data) -> SecIdentity? {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: ""] as CFDictionary
        guard SecPKCS12Import(pkcs12 as CFData, options, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let raw = first[kSecImportItemIdentity as String]
        else { return nil }
        return (raw as! SecIdentity)
    }
}
