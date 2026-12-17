"""PairingPAKE mutants (Sources/StreamProtocol/PairingPAKE.swift): each changes the exchange in one
place, must compile and make pairing-pake/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/StreamProtocol/PairingPAKE.swift"
M = [
    # The generator binds the code and both keys.
    ("the generator ignores the code", F, "material.append(Data(code.utf8))", "material.append(Data())"),
    ("the generator ignores the device's key", F, "material.append(context.deviceFingerprint)", "material.append(Data())"),
    ("the generator ignores the Mac's key", F, "material.append(context.macFingerprint)", "material.append(Data())"),
    ("a five-digit code gives a generator", F, "guard code.count == PairingCode.length,", "guard code.count >= 1,"),
    ("a non-digit code gives a generator", F, "code.allSatisfy({ $0.isASCII && $0.isNumber })", "code.allSatisfy({ $0.isASCII })"),
    # Elligator2 always lands on the curve.
    ("Elligator2 can land on the twist", F, "let x = e.isSquare ? u : -(u + Field25519.a)", "let x = u"),
    # The field arithmetic.
    ("the field's a is off by one", F, "static let a = Field25519([486662])", "static let a = Field25519([486661])"),
    ("a product drops a limb", F, "for j in 0..<15 { t[i + j] += x.limbs[i] * y.limbs[j] }",
     "for j in 0..<14 { t[i + j] += x.limbs[i] * y.limbs[j] }"),
    ("the inverse is not Fermat's", F, "static let pMinus2: [UInt64] = subtracting(2)",
     "static let pMinus2: [UInt64] = subtracting(3)"),
    ("limbs serialized in the wrong order", F, "for limb in limbs {", "for limb in limbs.reversed() {"),
    ("no reduction mod p", F, "if !lexicographicallyLess(t, p) {", "if true {"),
    ("the fold forgets 2^255 = 19", F, "next[i - 15] += 19 * t[i]", "next[i - 15] += t[i]"),
    ("the limb mask drops a bit", F, "static let mask: UInt64 = (1 << 17) - 1", "static let mask: UInt64 = (1 << 17) - 2"),
]
sys.exit(0 if module.mutate("pairing-pake", M, sys.argv[1]) else 1)
