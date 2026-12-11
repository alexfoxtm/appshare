package sill.protocol

import java.net.InetAddress

/**
 * Classifies a host before any socket is opened. Tailscale's CGNAT range, its IPv6 range and
 * MagicDNS names are never a direct destination: those belong to the embedded node.
 */
object NetAddress {
    fun normalize(host: String): String {
        var h = host.trim()
        if (h.startsWith("[")) h = h.substringAfter("[").substringBefore("]")
        h = h.substringBefore("%").trim().trimEnd('.')
        return h
    }

    fun isMagicDns(host: String): Boolean {
        val h = normalize(host).lowercase()
        return h == "ts.net" || h.endsWith(".ts.net")
    }

    fun isLoopback(host: String): Boolean {
        val h = normalize(host).lowercase()
        if (h == "localhost") return true
        ipv4(h)?.let { return it[0] == 127.toByte() }
        ipv6(h)?.let { raw ->
            if (isV6Loopback(raw)) return true
            if (isV4Mapped(raw)) return raw[12] == 127.toByte()
            return false
        }
        return false
    }

    fun isTailnet(host: String): Boolean {
        val h = normalize(host)
        ipv4(h)?.let { return it[0] == 100.toByte() && (it[1].toInt() and 0xff) in 64..127 }
        ipv6(h)?.let { return isTailnetV6(it) }
        return false
    }

    /** A system socket to [host] is allowed only when neither it nor a resolved address is tailnet or loopback. */
    fun allowsDirect(host: String, resolved: List<String> = emptyList()): Boolean {
        if (isMagicDns(host) || isTailnet(host) || isLoopback(host)) return false
        return resolved.none { isMagicDns(it) || isTailnet(it) || isLoopback(it) }
    }

    /**
     * Resolves a normal name when that can be done without asking MagicDNS.
     * An empty list means resolution was not feasible; the caller still refuses names that are
     * already tailnet literals.
     */
    fun lookup(host: String): List<String> {
        val h = normalize(host)
        if (h.isEmpty() || isMagicDns(h) || isTailnet(h) || isLoopback(h) || looksNumeric(h)) return emptyList()
        return try {
            InetAddress.getAllByName(h).mapNotNull { it.hostAddress?.substringBefore("%") }
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun looksNumeric(host: String): Boolean {
        if (host.contains(":")) {
            return host.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' || it == ':' || it == '.' }
        }
        return host.count { it == '.' } == 3 && host.all { it.isDigit() || it == '.' }
    }

    private fun ipv4(host: String): ByteArray? {
        val parts = host.split('.')
        if (parts.size != 4) return null
        val out = ByteArray(4)
        for (i in 0..3) {
            val part = parts[i]
            if (part.isEmpty() || part.length > 3 || (part.length > 1 && part[0] == '0')) return null
            val n = part.toIntOrNull() ?: return null
            if (n !in 0..255) return null
            out[i] = n.toByte()
        }
        return out
    }

    private fun ipv6(host: String): ByteArray? {
        val h = host.lowercase()
        if (!h.contains(":")) return null
        if (!h.all { it in '0'..'9' || it in 'a'..'f' || it == ':' || it == '.' }) return null
        val raw = try { InetAddress.getByName(h).address } catch (_: Exception) { return null }
        if (raw.size == 16) return raw
        // A resolver can collapse an IPv4-mapped literal to 4 bytes. Keep the mapped form so
        // 100.64.0.0/10 and 127.0.0.0/8 are still refused.
        if (raw.size == 4) {
            return ByteArray(16).also {
                it[10] = 0xff.toByte()
                it[11] = 0xff.toByte()
                raw.copyInto(it, 12)
            }
        }
        return null
    }

    private fun isV6Loopback(raw: ByteArray): Boolean =
        raw.size == 16 && raw.slice(0..14).all { it == 0.toByte() } && raw[15] == 1.toByte()

    private fun isV4Mapped(raw: ByteArray): Boolean =
        raw.size == 16 && raw.slice(0..9).all { it == 0.toByte() } && raw[10] == 0xff.toByte() && raw[11] == 0xff.toByte()

    private fun isTailnetV6(raw: ByteArray): Boolean {
        if (raw.size != 16) return false
        // IPv4-mapped tailnet addresses are the same route as the IPv4 range.
        if (isV4Mapped(raw)) {
            val v4 = byteArrayOf(raw[12], raw[13], raw[14], raw[15])
            return v4[0] == 100.toByte() && (v4[1].toInt() and 0xff) in 64..127
        }
        // fd7a:115c:a1e0::/48
        return raw[0] == 0xfd.toByte() && raw[1] == 0x7a.toByte() && raw[2] == 0x11.toByte() &&
            raw[3] == 0x5c.toByte() && raw[4] == 0xa1.toByte() && raw[5] == 0xe0.toByte()
    }
}
