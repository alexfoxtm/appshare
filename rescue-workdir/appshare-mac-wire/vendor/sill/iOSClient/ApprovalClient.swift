import ApprovalCore
import Foundation
import Security

/// Signs one sudo challenge with the Secure Enclave key after the sheet's biometric button.
/// StreamClient does not call this. A decline returns nil and types nothing.
enum ApprovalClient {
    static func sign(challenge: Data, key: SecKey, now: UInt64, memory: inout ApprovalNonceMemory) -> Data? {
        guard let parsed = ApprovalCodec.parseApprove(challenge),
              ApprovalPhone.maySign(issuedAt: parsed.issuedAt, expiresAt: parsed.expiresAt, now: now,
                                     nonce: parsed.nonce, memory: &memory) else { return nil }
        let algorithm = SecKeyAlgorithm.ecdsaSignatureMessageX962SHA256
        guard SecKeyIsAlgorithmSupported(key, .sign, algorithm) else { return nil }
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, algorithm, challenge as CFData, &error) as Data? else { return nil }
        return signature
    }
}
