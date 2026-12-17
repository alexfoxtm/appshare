package sill.protocol

import java.math.BigInteger

/**
 * X25519 (RFC 7748) over BigInteger: the typed code's PAKE needs one scalar multiplication of an
 * arbitrary point, which Android's platform KeyAgreement does not offer below API 33. One pairing
 * does a handful, so this clarity beats limb arithmetic; ProtocolTest checks it against RFC 7748
 * and the Swift vectors.
 */
object X25519 {
    private val P: BigInteger = BigInteger.ONE.shiftLeft(255).subtract(BigInteger.valueOf(19))
    private val A24 = BigInteger.valueOf(121665)
    private val ONE = BigInteger.ONE
    private val ZERO = BigInteger.ZERO

    private fun le(b: ByteArray): BigInteger {
        val be = ByteArray(b.size)
        for (i in b.indices) be[i] = b[b.size - 1 - i]
        return BigInteger(1, be)
    }

    private fun le32(v: BigInteger): ByteArray {
        val be = v.mod(P).toByteArray()
        return ByteArray(32) { i ->
            val j = be.size - 1 - i
            if (j >= 0) be[j] else 0
        }
    }

    /** The u-coordinate [u] times the scalar [k], clamped as the RFC says. 32 bytes, little-endian. */
    fun scalarMult(k: ByteArray, u: ByteArray): ByteArray {
        require(k.size == 32 && u.size == 32) { "32 bytes" }
        val kk = k.copyOf()
        kk[0] = (kk[0].toInt() and 248).toByte()
        kk[31] = ((kk[31].toInt() and 127) or 64).toByte()
        val n = le(kk)
        val x1 = le(u).and(ONE.shiftLeft(255).subtract(ONE))
        var x2 = ONE; var z2 = ZERO; var x3 = x1; var z3 = ONE
        var swap = 0
        for (t in 254 downTo 0) {
            val kt = n.shiftRight(t).and(ONE).toInt()
            swap = swap xor kt
            if (swap == 1) {
                val tx = x2; x2 = x3; x3 = tx
                val tz = z2; z2 = z3; z3 = tz
            }
            swap = kt
            val a = x2.add(z2).mod(P)
            val aa = a.multiply(a).mod(P)
            val b = x2.subtract(z2).mod(P)
            val bb = b.multiply(b).mod(P)
            val e = aa.subtract(bb).mod(P)
            val c = x3.add(z3).mod(P)
            val d = x3.subtract(z3).mod(P)
            val da = d.multiply(a).mod(P)
            val cb = c.multiply(b).mod(P)
            x3 = da.add(cb).pow(2).mod(P)
            z3 = x1.multiply(da.subtract(cb).pow(2)).mod(P)
            x2 = aa.multiply(bb).mod(P)
            z2 = e.multiply(aa.add(A24.multiply(e))).mod(P)
        }
        if (swap == 1) {
            val tx = x2; x2 = x3; x3 = tx
            val tz = z2; z2 = z3; z3 = tz
        }
        // A low-order input lands on the identity: the RFC's all-zero output, not a division by 0.
        if (z2.signum() == 0) return ByteArray(32)
        return le32(x2.multiply(z2.modInverse(P)).mod(P))
    }
}
