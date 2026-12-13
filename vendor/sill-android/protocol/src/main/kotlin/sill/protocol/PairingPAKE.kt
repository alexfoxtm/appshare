package sill.protocol

/**
 * The typed code's password-authenticated exchange, the Galaxy's copy of the Mac's
 * `PairingPAKE` (Swift): a CPace-style PAKE over X25519. The six digits pick a generator G; each
 * side sends one scalar multiple of it, and the shared secret is (yD·yM)·G. A transcript gives an
 * eavesdropper no way to test a code guess (that is computational Diffie-Hellman), so every guess
 * is an online one against the Mac's five-try window, not an offline grind of 10⁶ candidates.
 *
 * G binds the code and both TLS fingerprints, so a relay, which shows each side a different key,
 * makes the two sides derive different groups and different confirmations. The Mac's confirmation
 * still feeds the six-digit comparison, unchanged.
 */
object PairingPAKE {
    const val LABEL = "appshare-pair-pake-v1"

    // Curve25519: y^2 = x^3 + A x^2 + x. Elligator2 maps a field element onto it (RFC 9380's
    // map_to_curve_elligator2 for curve25519: A = 486662, Z = 2), so a hash always becomes a curve
    // point and never a point of the quadratic twist.
    private val P = java.math.BigInteger.ONE.shiftLeft(255).subtract(java.math.BigInteger.valueOf(19))
    private val A = java.math.BigInteger.valueOf(486662)
    private val Z = java.math.BigInteger.valueOf(2)

    private fun fromLittle(b: ByteArray): java.math.BigInteger {
        val be = ByteArray(b.size + 1)
        for (i in b.indices) be[b.size - i] = b[i]
        return java.math.BigInteger(be)
    }

    private fun toLittle(n: java.math.BigInteger): ByteArray {
        val be = n.toByteArray()
        val out = ByteArray(32)
        for (i in 0 until minOf(32, be.size)) out[i] = be[be.size - 1 - i]
        return out
    }

    private fun isSquare(e: java.math.BigInteger): Boolean =
        e.signum() == 0 || e.modPow(P.subtract(java.math.BigInteger.ONE).shiftRight(1), P) == java.math.BigInteger.ONE

    /** A curve point's u-coordinate from 32 bytes: on the curve, never the twist (Elligator2). */
    internal fun elligator2(h: ByteArray): ByteArray {
        val r = fromLittle(h).mod(P)
        val w = Z.multiply(r).multiply(r).mod(P)
        val d = java.math.BigInteger.ONE.add(w).mod(P)
        val u = if (d.signum() == 0) java.math.BigInteger.ZERO else A.negate().multiply(d.modInverse(P)).mod(P)
        val e = u.multiply(u).multiply(u).add(A.multiply(u).multiply(u)).add(u).mod(P)
        val x = if (isSquare(e)) u else u.negate().subtract(A).mod(P)
        return toLittle(x)
    }

    /** Whether the u-coordinate is a point of Curve25519, not of its twist. */
    internal fun onCurve(u: ByteArray): Boolean {
        val x = fromLittle(u)
        return isSquare(x.multiply(x).multiply(x).add(A.multiply(x).multiply(x)).add(x).mod(P))
    }

    private val LOW_ORDER: Set<String> by lazy {
        val p = java.math.BigInteger.ONE.shiftLeft(255).subtract(java.math.BigInteger.valueOf(19))
        fun le(n: java.math.BigInteger): String {
            val be = n.toByteArray()
            val out = ByteArray(32) { i ->
                val j = be.size - 1 - i
                if (j >= 0) be[j] else 0
            }
            return B64u.encode(out)
        }
        setOf(
            B64u.encode(ByteArray(32)),
            B64u.encode(byteArrayOf(1) + ByteArray(31)),
            B64u.encode(hex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800")),
            B64u.encode(hex("5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157")),
            le(p.subtract(java.math.BigInteger.ONE)), le(p), le(p.add(java.math.BigInteger.ONE)),
        )
    }

    class DeviceStart internal constructor(val scalar: ByteArray, val fpDev: ByteArray, val fpMac: ByteArray, val message: ByteArray)

    /** The device's side once the Mac answered: its proof, the Mac's proof, and the six digits. */
    class DeviceFinish(val deviceProof: ByteArray, val macProof: ByteArray) {
        val compareCode: String get() = PairingCompareCode.code(macProof)
    }

    /** The Mac's answer, for the checks: its message, its proof and what it expects back. */
    class MacChallenge(val message: ByteArray, val macProof: ByteArray, val expectedDeviceProof: ByteArray) {
        val compareCode: String get() = PairingCompareCode.code(macProof)
    }

    fun generator(code: String, fpDev: ByteArray, fpMac: ByteArray): ByteArray? {
        if (code.length != 6 || !code.all { it in '0'..'9' }) return null
        for (counter in 0..255) {
            val material = LABEL.toByteArray() + byteArrayOf(0) + code.toByteArray() + byteArrayOf(0) + fpDev + fpMac +
                byteArrayOf(counter.toByte())
            val h = Crypto.sha256(material)
            h[31] = (h[31].toInt() and 0x7f).toByte()
            val g = elligator2(h)
            if (!LOW_ORDER.contains(B64u.encode(g))) return g
        }
        return null
    }

    fun deviceStart(code: String, fpDev: ByteArray, fpMac: ByteArray, scalar: ByteArray = Crypto.randomBytes(32)): DeviceStart? {
        val g = generator(code, fpDev, fpMac) ?: return null
        val message = X25519.scalarMult(scalar, g)
        if (message.all { it == 0.toByte() }) return null
        return DeviceStart(scalar, fpDev, fpMac, message)
    }

    fun deviceFinish(start: DeviceStart, macMessage: ByteArray): DeviceFinish? {
        if (macMessage.size != 32) return null
        val shared = X25519.scalarMult(start.scalar, macMessage)
        if (shared.all { it == 0.toByte() }) return null
        val (device, mac) = keys(shared, transcript(start.fpDev, start.fpMac, start.message, macMessage)) ?: return null
        return DeviceFinish(device, mac)
    }

    fun macAnswer(code: String, fpDev: ByteArray, fpMac: ByteArray, deviceMessage: ByteArray,
                  scalar: ByteArray = Crypto.randomBytes(32)): MacChallenge? {
        if (deviceMessage.size != 32) return null
        val g = generator(code, fpDev, fpMac) ?: return null
        val message = X25519.scalarMult(scalar, g)
        if (message.all { it == 0.toByte() }) return null
        val shared = X25519.scalarMult(scalar, deviceMessage)
        if (shared.all { it == 0.toByte() }) return null
        val (device, mac) = keys(shared, transcript(fpDev, fpMac, deviceMessage, message)) ?: return null
        return MacChallenge(message, mac, device)
    }

    fun transcript(fpDev: ByteArray, fpMac: ByteArray, deviceMessage: ByteArray, macMessage: ByteArray): ByteArray =
        LABEL.toByteArray() + byteArrayOf(0) + fpDev + fpMac + deviceMessage + macMessage

    fun keys(shared: ByteArray, transcript: ByteArray): Pair<ByteArray, ByteArray>? {
        val digest = Crypto.sha256(transcript)
        val prk = hkdf(shared, digest, (LABEL + " keys").toByteArray()) ?: return null
        return Crypto.hmacSha256(prk, "device".toByteArray() + digest) to
            Crypto.hmacSha256(prk, "mac".toByteArray() + digest)
    }

    /** HKDF-SHA256 (extract, then one 32-byte expand block). */
    private fun hkdf(ikm: ByteArray, salt: ByteArray, info: ByteArray): ByteArray {
        val prk = Crypto.hmacSha256(salt, ikm)
        return Crypto.hmacSha256(prk, info + byteArrayOf(1))
    }

    /** Constant-time check of the device's proof against the one the Mac expected. */
    fun isValidDeviceProof(proof: ByteArray, expected: ByteArray): Boolean =
        proof.isNotEmpty() && proof.size == expected.size && Crypto.equal(proof, expected)
}
