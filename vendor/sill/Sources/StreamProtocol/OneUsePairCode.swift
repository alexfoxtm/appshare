import CryptoKit
import Foundation

/// A pairing QR's secret, or a typed code, spent by the first proof that may pair.
///
/// A second redeem of the same secret does not pair. Spending the secret is not trust:
/// Codes Match on both sides is still required before a device is saved.
public struct OneUsePairCode: Equatable, Sendable {
    private var spent: [Data] = []

    public init() {}

    /// True the first time `secret` is redeemed. False afterwards, including when a window
    /// is opened again with that same secret.
    public mutating func redeem(_ secret: Data) -> Bool {
        let digest = Data(SHA256.hash(data: secret))
        if spent.contains(digest) { return false }
        spent.append(digest)
        return true
    }

    /// Whether `secret` was already redeemed. Spends nothing.
    public func isSpent(_ secret: Data) -> Bool {
        spent.contains(Data(SHA256.hash(data: secret)))
    }
}
