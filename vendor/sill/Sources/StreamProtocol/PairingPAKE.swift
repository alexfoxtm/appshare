import CryptoKit
import Foundation

/// The typed code's password-authenticated exchange: a CPace-style PAKE over X25519, built from
/// the crypto the platforms already ship (CryptoKit on Apple, BigInteger on Android).
///
/// The six-digit code never becomes a key that a transcript can be checked against. It picks a
/// generator G of the X25519 group, and each side sends one scalar multiple of it:
///
///     device: Y_D = y_D · G          Mac: Y_M = y_M · G
///     shared = y_D · Y_M = y_M · Y_D = (y_D · y_M) · G
///
/// G is a real Curve25519 point: the hash is mapped onto the curve with Elligator2, as CPace does,
/// never used as a raw u-coordinate. A raw hash is on the curve only about half the time, and a
/// scalar multiple keeps the side it starts on, so the Mac's answer would tell a curve point from
/// a twist point, one bit of the code per exchange. After the map the answer's side says nothing.
///
/// An eavesdropper with Y_D and Y_M cannot test a code guess: for a candidate G′ it would have to
/// decide whether Y_D is a multiple of G′ with the same multiplier as Y_M, which is the
/// computational Diffie–Hellman problem, not a hash comparison. So every guess costs a live
/// exchange with one of the two parties, and the Mac's window allows five (`PairingWindow`).
/// That closes the offline grind the plain `PBKDF2(code)` proof allowed: 10⁶ candidates against an
/// intercepted HMAC, a few GPUs and the comparison minute.
///
/// G binds the code *and* both TLS fingerprints (`generator`), so a relay, which presents a
/// different key on each side, makes the two sides derive different groups and different keys.
/// The keys then bind the whole transcript, and the Mac's confirmation still feeds the six-digit
/// comparison (`PairingCompareCode`), unchanged: the comparison is a second, independent guard.
///
/// Messages are 32-byte X25519 u-coordinates (base64url on the wire). A low-order peer value
/// makes the shared secret all zero, which is refused; a generator that maps to a low-order point
/// is skipped by hashing again with a counter.
public enum PairingPAKE {
    public static let label = "appshare-pair-pake-v1"

    /// The two TLS keys of the connection, as each side saw them. Never from a message.
    public struct Context: Equatable, Sendable {
        public let deviceFingerprint: Data
        public let macFingerprint: Data

        public init(deviceFingerprint: Data, macFingerprint: Data) {
            self.deviceFingerprint = deviceFingerprint
            self.macFingerprint = macFingerprint
        }
    }

    /// The device's first message and the state it keeps for the Mac's answer.
    public struct DeviceStart {
        let privateKey: Curve25519.KeyAgreement.PrivateKey
        let context: Context
        public let message: Data
    }

    /// What the device keeps once the Mac answered: both confirmations, and the six digits.
    public struct DeviceFinish: Equatable, Sendable {
        /// base64url on the wire: the device's answer to the Mac.
        public let deviceProof: Data
        /// The Mac's proof, which the device checks before it shows the digits.
        public let macProof: Data
        /// The six digits, from `macProof` (PairingCompareCode).
        public let compareCode: String
    }

    /// The Mac's answer to a device's first message: its own message, and what it will expect back.
    public struct MacChallenge {
        public let message: Data
        public let macProof: Data
        public let compareCode: String
        /// Kept by the window; never sent.
        public let expectedDeviceProof: Data
    }

    /// A fresh device message for `code`, or nil for a code that is not six digits or a random
    /// source that failed. Cheap (one X25519), unlike the old 600,000-round PBKDF2.
    public static func deviceStart(code: String, context: Context) -> DeviceStart? {
        guard let generator = generator(code: code, context: context),
              let g = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: generator) else { return nil }
        let key = Curve25519.KeyAgreement.PrivateKey()
        guard let message = scalarMult(key, g), !isAllZero(message) else { return nil }
        return DeviceStart(privateKey: key, context: context, message: message)
    }

    /// The device's side once the Mac's message arrives: nil if it is malformed, low order, or
    /// the exchange degenerates.
    public static func deviceFinish(_ start: DeviceStart, macMessage: Data) -> DeviceFinish? {
        guard macMessage.count == 32, let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: macMessage),
              let shared = scalarMult(start.privateKey, peer), !isAllZero(shared) else { return nil }
        let transcript = transcript(context: start.context, deviceMessage: start.message, macMessage: macMessage)
        guard let keys = keys(shared: shared, transcript: transcript) else { return nil }
        return DeviceFinish(deviceProof: keys.device, macProof: keys.mac, compareCode: PairingCompareCode.code(macProof: keys.mac))
    }

    /// The Mac's answer to a device message: nil if it is malformed, low order, or degenerates.
    public static func macAnswer(code: String, context: Context, deviceMessage: Data) -> MacChallenge? {
        guard deviceMessage.count == 32,
              let generator = generator(code: code, context: context),
              let g = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: generator),
              let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: deviceMessage) else { return nil }
        let key = Curve25519.KeyAgreement.PrivateKey()
        guard let message = scalarMult(key, g), !isAllZero(message),
              let shared = scalarMult(key, peer), !isAllZero(shared) else { return nil }
        let transcript = transcript(context: context, deviceMessage: deviceMessage, macMessage: message)
        guard let keys = keys(shared: shared, transcript: transcript) else { return nil }
        return MacChallenge(message: message, macProof: keys.mac, compareCode: PairingCompareCode.code(macProof: keys.mac),
                            expectedDeviceProof: keys.device)
    }

    /// The Mac's check of the device's answer, in constant time.
    public static func isValidDeviceProof(_ proof: Data, expected: Data) -> Bool {
        proof.count == expected.count && proof.count > 0 && constantTimeEqual(proof, expected)
    }

    // MARK: The pieces

    /// G: SHA-256 over the label, the code and both fingerprints, mapped onto Curve25519 with
    /// Elligator2 (RFC 9380's map_to_curve_elligator2: A = 486662, Z = 2), with a counter that is
    /// only advanced for the (astronomically unlikely) low-order output. A raw hash as a
    /// u-coordinate is on the curve only about half the time, and the Mac's answer keeps the
    /// side it is on: that would leak one bit of the code per exchange. Elligator2 always lands
    /// on the curve, so the answer tells a curve point from a twist point for no code.
    public static func generator(code: String, context: Context) -> Data? {
        guard code.count == PairingCode.length, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        for counter in UInt8(0)...UInt8(255) {
            var material = Data(label.utf8)
            material.append(0)
            material.append(Data(code.utf8))
            material.append(0)
            material.append(context.deviceFingerprint)
            material.append(context.macFingerprint)
            material.append(counter)
            var candidate = Data(SHA256.hash(data: material))
            candidate[candidate.count - 1] &= 0x7f
            let g = elligator2(candidate)
            if !isLowOrder(g) { return g }
        }
        return nil
    }

    /// A curve point's u-coordinate from 32 bytes: always on Curve25519, never on its twist.
    static func elligator2(_ h: Data) -> Data {
        let r = Field25519(h)
        let w = Field25519.two * r * r
        let d = Field25519.one + w
        let u = d.isZero ? Field25519.zero : (-Field25519.a) * d.inverse
        let e = u * u * u + Field25519.a * u * u + u
        let x = e.isSquare ? u : -(u + Field25519.a)
        return x.data
    }

    /// Whether the u-coordinate is a point of Curve25519, not of its twist.
    static func isOnCurve(_ u: Data) -> Bool {
        let x = Field25519(u)
        return (x * x * x + Field25519.a * x * x + x).isSquare
    }

    /// F_p, p = 2^255 − 19, as 15 limbs of 17 bits (255 = 15·17, so 2^255 is limb 15 and folds
    /// into limb 0 with the factor 19). CryptoKit has no field arithmetic to borrow.
    struct Field25519: Equatable {
        static let mask: UInt64 = (1 << 17) - 1
        static let p: [UInt64] = {
            var limbs = [UInt64](repeating: mask, count: 15)
            limbs[0] = (1 << 17) - 19
            return limbs
        }()
        static let a = Field25519([486662])
        static let zero = Field25519(0)
        static let one = Field25519(1)
        static let two = Field25519(2)

        var limbs: [UInt64]

        init(_ limbs: [UInt64]) { self.limbs = Field25519.reduce(limbs) }
        init(_ value: UInt64) { self.init([value]) }
        init(_ data: Data) {
            var limbs = [UInt64](repeating: 0, count: 15)
            var bit = 0
            for byte in data {
                var v = UInt64(byte)
                var remaining = 8
                while remaining > 0 && bit < 255 {
                    let limb = bit / 17, offset = bit % 17
                    let take = min(17 - offset, remaining)
                    limbs[limb] |= (v & ((1 << UInt64(take)) - 1)) << UInt64(offset)
                    v >>= UInt64(take)
                    remaining -= take
                    bit += take
                }
                if bit >= 255 { break }
            }
            self.init(limbs)
        }

        var data: Data {
            var out = [UInt8](repeating: 0, count: 32)
            var bit = 0
            for limb in limbs {
                var v = limb
                var remaining = 17
                while remaining > 0 && bit < 256 {
                    let byte = bit / 8, offset = bit % 8
                    let take = min(8 - offset, remaining)
                    out[byte] |= UInt8((v & ((1 << UInt64(take)) - 1)) << UInt64(offset))
                    v >>= UInt64(take)
                    remaining -= take
                    bit += take
                }
            }
            return Data(out)
        }

        var isZero: Bool { limbs.allSatisfy { $0 == 0 } }

        static prefix func - (x: Field25519) -> Field25519 { zero - x }

        static func + (x: Field25519, y: Field25519) -> Field25519 {
            Field25519((0..<15).map { x.limbs[$0] + y.limbs[$0] })
        }

        /// x − y: (x + p) − y, so nothing borrows below zero.
        static func - (x: Field25519, y: Field25519) -> Field25519 {
            var t = [UInt64](repeating: 0, count: 16)
            var carry: UInt64 = 0
            for i in 0..<15 {
                let s = x.limbs[i] + p[i] + carry
                t[i] = s & mask
                carry = s >> 17
            }
            t[15] = carry
            var borrow: Int64 = 0
            for i in 0..<16 {
                let v = Int64(t[i]) - (i < 15 ? Int64(y.limbs[i]) : 0) - borrow
                if v < 0 { t[i] = UInt64(v + (1 << 17)); borrow = 1 } else { t[i] = UInt64(v); borrow = 0 }
            }
            return Field25519(t)
        }

        static func * (x: Field25519, y: Field25519) -> Field25519 {
            var t = [UInt64](repeating: 0, count: 29)
            for i in 0..<15 {
                for j in 0..<15 { t[i + j] += x.limbs[i] * y.limbs[j] }
            }
            return Field25519(t)
        }

        /// a^e, square and multiply over the 255 bits of e (15 limbs).
        static func pow(_ a: Field25519, _ e: [UInt64]) -> Field25519 {
            var result = one
            var base = a
            for bit in 0..<255 {
                if (e[bit / 17] >> UInt64(bit % 17)) & 1 == 1 { result = result * base }
                base = base * base
            }
            return result
        }

        /// a^(p−2), Fermat.
        var inverse: Field25519 { Field25519.pow(self, Field25519.pMinus2) }

        /// Euler's criterion: 0 counts as a square.
        var isSquare: Bool {
            isZero || Field25519.pow(self, Field25519.halfP) == Field25519.one
        }

        static let pMinus2: [UInt64] = subtracting(2)
        static let halfP: [UInt64] = shiftedRight(subtracting(1))

        private static func subtracting(_ k: UInt64) -> [UInt64] {
            var r = p
            var borrow = k
            var i = 0
            while borrow > 0 {
                if r[i] >= borrow { r[i] -= borrow; borrow = 0 }
                else { r[i] = r[i] + (1 << 17) - borrow; borrow = 1; i += 1 }
            }
            return r
        }

        private static func shiftedRight(_ a: [UInt64]) -> [UInt64] {
            var r = a
            var carry: UInt64 = 0
            for i in stride(from: 14, through: 0, by: -1) {
                let v = r[i]
                r[i] = (v >> 1) | (carry << 16)
                carry = v & 1
            }
            return r
        }

        private static func carry(_ t: inout [UInt64]) {
            var c: UInt64 = 0
            for i in 0..<t.count {
                let v = t[i] + c
                t[i] = v & mask
                c = v >> 17
            }
            while c > 0 {
                t.append(c & mask)
                c >>= 17
            }
        }

        private static func reduce(_ input: [UInt64]) -> [UInt64] {
            var t = input
            if t.count < 15 { t += [UInt64](repeating: 0, count: 15 - t.count) }
            carry(&t)
            while t.count > 15 {
                var next = Array(t[0..<15])
                for i in 15..<t.count { next[i - 15] += 19 * t[i] }
                t = next
                carry(&t)
            }
            if !lexicographicallyLess(t, p) {
                var borrow: Int64 = 0
                for i in 0..<15 {
                    let v = Int64(t[i]) - Int64(p[i]) - borrow
                    if v < 0 { t[i] = UInt64(v + (1 << 17)); borrow = 1 } else { t[i] = UInt64(v); borrow = 0 }
                }
            }
            return t
        }

        private static func lexicographicallyLess(_ a: [UInt64], _ b: [UInt64]) -> Bool {
            for i in stride(from: 14, through: 0, by: -1) where a[i] != b[i] { return a[i] < b[i] }
            return false
        }
    }

    static func transcript(context: Context, deviceMessage: Data, macMessage: Data) -> Data {
        var t = Data(label.utf8)
        t.append(0)
        t.append(context.deviceFingerprint)
        t.append(context.macFingerprint)
        t.append(deviceMessage)
        t.append(macMessage)
        return t
    }

    struct Keys { let device: Data; let mac: Data }

    static func keys(shared: Data, transcript: Data) -> Keys? {
        let digest = Data(SHA256.hash(data: transcript))
        let prk = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: shared), salt: digest,
                                        info: Data("\(label) keys".utf8), outputByteCount: 32)
        let device = Data(HMAC<SHA256>.authenticationCode(for: Data("device".utf8) + digest, using: prk))
        let mac = Data(HMAC<SHA256>.authenticationCode(for: Data("mac".utf8) + digest, using: prk))
        return Keys(device: device, mac: mac)
    }

    static func scalarMult(_ key: Curve25519.KeyAgreement.PrivateKey,
                           _ peer: Curve25519.KeyAgreement.PublicKey) -> Data? {
        guard let secret = try? key.sharedSecretFromKeyAgreement(with: peer) else { return nil }
        return secret.withUnsafeBytes { Data($0) }
    }

    static func isAllZero(_ data: Data) -> Bool { data.allSatisfy { $0 == 0 } }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for (x, y) in zip(a, b) { difference |= x ^ y }
        return difference == 0
    }

    /// X25519's small-order u-coordinates (libsodium's blacklist): 0 and 1, two points of order
    /// 8, p−1, p and p+1. A generator among these would make every shared secret the identity.
    static func isLowOrder(_ u: Data) -> Bool {
        guard u.count == 32 else { return true }
        let p = Data([0xed] + [UInt8](repeating: 0xff, count: 30) + [0x7f])
        let pMinusOne = Data([0xec] + [UInt8](repeating: 0xff, count: 30) + [0x7f])
        let pPlusOne = Data([0xee] + [UInt8](repeating: 0xff, count: 30) + [0x7f])
        let zero = Data(repeating: 0, count: 32)
        var one = Data(repeating: 0, count: 32); one[0] = 1
        let order8a = Data([0xe0, 0xeb, 0x7a, 0x7c, 0x3b, 0x41, 0xb8, 0xae, 0x16, 0x56, 0xe3, 0xfa, 0xf1, 0x9f, 0xc4, 0x6a,
                            0xda, 0x09, 0x8d, 0xeb, 0x9c, 0x32, 0xb1, 0xfd, 0x86, 0x62, 0x05, 0x16, 0x5f, 0x49, 0xb8, 0x00])
        let order8b = Data([0x5f, 0x9c, 0x95, 0xbc, 0xa3, 0x50, 0x8c, 0x24, 0xb1, 0xd0, 0xb1, 0x55, 0x9c, 0x83, 0xef, 0x5b,
                            0x04, 0x44, 0x5c, 0xc4, 0x58, 0x1c, 0x8e, 0x86, 0xd8, 0x22, 0x4e, 0xdd, 0xd0, 0x9f, 0x11, 0x57])
        return [zero, one, order8a, order8b, pMinusOne, p, pPlusOne].contains(u)
    }
}
