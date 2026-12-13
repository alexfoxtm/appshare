import Foundation
import StreamProtocol

/// One paired device's exact last confirmed shared Mac app, bound to this Mac and to the device's
/// current pairing lifetime (`pairedAt`). Persisted only when signed by this Mac's `HostIdentity`
/// private key so another process of the same user cannot inject or swap a bundle in defaults.
package struct LastSharedAppRecord: Codable, Equatable, Sendable {
    package static let formatVersion = 1

    package var version: Int
    package var macID: String
    /// base64url of the paired device's 32-byte SPKI SHA-256 fingerprint.
    package var deviceFingerprint: String
    /// Exact `PairedDevice.pairedAt` of the current pairing; re-pairing invalidates prior records.
    package var pairedAt: Double
    package var bundleID: String
    /// Canonical resolved `.app` bundle path verified on this Mac at share confirmation time.
    package var bundlePath: String
    /// Seconds since 1970 when the share was confirmed.
    package var confirmedAt: Double
    /// Monotonic confirmation counter for this pairing.
    package var generation: UInt64

    package init(version: Int = Self.formatVersion, macID: String, deviceFingerprint: String,
                 pairedAt: Double, bundleID: String, bundlePath: String, confirmedAt: Double,
                 generation: UInt64) {
        self.version = version
        self.macID = macID
        self.deviceFingerprint = deviceFingerprint
        self.pairedAt = pairedAt
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.confirmedAt = confirmedAt
        self.generation = generation
    }
}

package struct SignedLastSharedAppRecord: Codable, Equatable, Sendable {
    package var record: LastSharedAppRecord
    /// base64url DER ECDSA P-256 / SHA-256 signature by this Mac's `HostIdentity`.
    package var signature: String

    package init(record: LastSharedAppRecord, signature: String) {
        self.record = record
        self.signature = signature
    }
}

/// Narrow per-pairing host memory of the exact last confirmed shared app, pure so checks can drive
/// signing, verification, pairing-lifetime invalidation, revocation, and bounded retention directly.
package struct LastSharedAppStore: Sendable {
    package static let maxEntries = 64
    private static let domainTag = Data("appshare-last-shared-app-v1\0".utf8)
    private static let maxPathUTF8Bytes = 1024

    private var records: [String: SignedLastSharedAppRecord] = [:]

    package init() {}

    package var isEmpty: Bool { records.isEmpty }
    package var count: Int { records.count }

    /// Deterministic, length-delimited canonical message signed by `HostIdentity.signRecord`.
    package static func signingMessage(for record: LastSharedAppRecord) -> Data {
        var data = Data()
        data.append(domainTag)
        appendUInt32(&data, UInt32(clamping: record.version))
        appendUInt64(&data, record.generation)
        appendUInt64(&data, record.pairedAt.bitPattern)
        appendUInt64(&data, record.confirmedAt.bitPattern)
        appendLengthPrefixed(&data, record.macID)
        appendLengthPrefixed(&data, record.deviceFingerprint)
        appendLengthPrefixed(&data, record.bundleID)
        appendLengthPrefixed(&data, record.bundlePath)
        return data
    }

    package static func isEligibleBundlePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= maxPathUTF8Bytes,
              path.hasPrefix("/"), path.hasSuffix(".app") else { return false }
        return path.unicodeScalars.allSatisfy {
            $0.properties.generalCategory != .control && $0.value != 0x7F
        }
    }

    /// Records the exact last confirmed share for one authenticated paired device. A share that
    /// cannot be recorded clears that device's older record so it is no longer offered.
    @discardableResult
    package mutating func recordConfirmedShare(deviceKey: Data, pairedAt: Double, macID: String,
                                               bundleID: String, bundlePath: String?, ownBundleID: String?,
                                               confirmedAt: Double,
                                               sign: (Data) -> Data?) -> SignedLastSharedAppRecord? {
        guard deviceKey.count == 32 else { return nil }
        let fp = Base64URL.encode(deviceKey)
        let previous = records.removeValue(forKey: fp)?.record
        guard !macID.isEmpty, pairedAt.isFinite, confirmedAt.isFinite,
              let cleanBundleID = WindowPickerState.Choice.validBundleID(bundleID),
              cleanBundleID != ownBundleID, let bundlePath,
              Self.isEligibleBundlePath(bundlePath) else { return nil }
        let previousGen: UInt64
        if let previous, previous.pairedAt == pairedAt, previous.macID == macID {
            previousGen = previous.generation
        } else {
            previousGen = 0
        }
        let nextGen = previousGen < UInt64.max ? previousGen + 1 : UInt64.max
        let record = LastSharedAppRecord(
            macID: macID,
            deviceFingerprint: fp,
            pairedAt: pairedAt,
            bundleID: cleanBundleID,
            bundlePath: bundlePath,
            confirmedAt: confirmedAt,
            generation: nextGen
        )
        guard let sig = sign(Self.signingMessage(for: record)), !sig.isEmpty else { return nil }
        let signed = SignedLastSharedAppRecord(record: record, signature: Base64URL.encode(sig))
        records[fp] = signed
        bound()
        return signed
    }

    /// Returns the verified record for `deviceKey` only while it is currently paired with the exact
    /// same `pairedAt`, bound to `macID`, valid, not this app itself, and authentically signed.
    package func verifiedRecord(for deviceKey: Data, macID: String, pairedAtByFingerprint: [String: Double],
                                ownBundleID: String?,
                                verify: (_ message: Data, _ signature: Data) -> Bool) -> LastSharedAppRecord? {
        guard deviceKey.count == 32, !macID.isEmpty else { return nil }
        let fp = Base64URL.encode(deviceKey)
        guard let expectedPairedAt = pairedAtByFingerprint[fp],
              let signed = records[fp],
              Self.validate(signed, expectedFingerprint: fp, expectedPairedAt: expectedPairedAt,
                            macID: macID, ownBundleID: ownBundleID, verify: verify) else { return nil }
        return signed.record
    }

    /// Restores only authentically signed records whose pairing is still current. Drops any
    /// tampered, foreign-Mac, unpaired, or stale-pairing entry. Returns whether any entry was dropped.
    @discardableResult
    package mutating func restore(_ data: Data?, macID: String, pairedAtByFingerprint: [String: Double],
                                  ownBundleID: String?,
                                  verify: (_ message: Data, _ signature: Data) -> Bool) -> Bool {
        guard let data, !macID.isEmpty,
              let decoded = try? JSONDecoder().decode([String: SignedLastSharedAppRecord].self, from: data) else {
            let had = !records.isEmpty
            records = [:]
            return had || data != nil
        }
        var kept: [String: SignedLastSharedAppRecord] = [:]
        for (fp, signed) in decoded {
            guard let expectedPairedAt = pairedAtByFingerprint[fp],
                  Self.validate(signed, expectedFingerprint: fp, expectedPairedAt: expectedPairedAt,
                                macID: macID, ownBundleID: ownBundleID, verify: verify) else { continue }
            kept[fp] = signed
        }
        let dropped = kept.count != decoded.count
        records = kept
        bound()
        return dropped || kept.count != records.count
    }

    @discardableResult
    package mutating func remove(deviceKey: Data) -> Bool {
        guard deviceKey.count == 32 else { return false }
        return remove(fingerprint: Base64URL.encode(deviceKey))
    }

    @discardableResult
    package mutating func remove(fingerprint: String) -> Bool {
        records.removeValue(forKey: fingerprint) != nil
    }

    @discardableResult
    package mutating func prune(pairedAtByFingerprint: [String: Double], macID: String, ownBundleID: String?,
                                verify: (_ message: Data, _ signature: Data) -> Bool) -> Bool {
        let before = records.count
        records = records.filter { fp, signed in
            guard let expectedPairedAt = pairedAtByFingerprint[fp] else { return false }
            return Self.validate(signed, expectedFingerprint: fp, expectedPairedAt: expectedPairedAt,
                                 macID: macID, ownBundleID: ownBundleID, verify: verify)
        }
        return records.count != before
    }

    package func encodedSnapshot() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(records)
    }

    private static func validate(_ signed: SignedLastSharedAppRecord, expectedFingerprint: String,
                                 expectedPairedAt: Double, macID: String, ownBundleID: String?,
                                 verify: (_ message: Data, _ signature: Data) -> Bool) -> Bool {
        let r = signed.record
        guard r.version == LastSharedAppRecord.formatVersion,
              r.macID == macID,
              r.deviceFingerprint == expectedFingerprint,
              let fpBytes = Base64URL.decode(expectedFingerprint), fpBytes.count == 32,
              r.pairedAt.isFinite, r.pairedAt == expectedPairedAt,
              r.confirmedAt.isFinite, r.generation >= 1,
              WindowPickerState.Choice.validBundleID(r.bundleID) == r.bundleID,
              r.bundleID != ownBundleID,
              isEligibleBundlePath(r.bundlePath),
              let sig = Base64URL.decode(signed.signature), !sig.isEmpty else { return false }
        return verify(signingMessage(for: r), sig)
    }

    private mutating func bound() {
        guard records.count > Self.maxEntries else { return }
        let excess = records.sorted {
            if $0.value.record.confirmedAt != $1.value.record.confirmedAt {
                return $0.value.record.confirmedAt < $1.value.record.confirmedAt
            }
            return $0.key < $1.key
        }.prefix(records.count - Self.maxEntries)
        for (key, _) in excess { records[key] = nil }
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64(_ data: inout Data, _ value: UInt64) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendLengthPrefixed(_ data: inout Data, _ string: String) {
        let bytes = Data(string.utf8)
        appendUInt32(&data, UInt32(bytes.count))
        data.append(bytes)
    }
}
