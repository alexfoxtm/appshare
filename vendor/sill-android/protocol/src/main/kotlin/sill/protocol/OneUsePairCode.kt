package sill.protocol

import java.security.MessageDigest

/**
 * A pairing QR's secret. The first call holds it until [finish]. A second call while it is held,
 * or after [finish] saved a Mac, does not pair. A failed attempt releases it so another address
 * of the same code can still be tried. Holding the secret is not trust: Codes Match still has to
 * agree before a device is saved.
 */
internal object OneUsePairCode {
    private val lock = Any()
    private val held = HashSet<String>()
    private val spent = HashSet<String>()

    fun claim(secret: ByteArray): Boolean = synchronized(lock) {
        val id = id(secret)
        if (id in spent || id in held) false else {
            held.add(id)
            true
        }
    }

    fun finish(secret: ByteArray, paired: Boolean) = synchronized(lock) {
        val id = id(secret)
        held.remove(id)
        if (paired) spent.add(id)
    }

    private fun id(secret: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(secret)
        return digest.joinToString("") { "%02x".format(it) }
    }
}
