package sill.android.embedded

import java.net.InetAddress
import java.net.UnknownHostException
import sill.protocol.NetAddress
import sill.protocol.PairLink

private val localName = Regex("(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+local\\.?", RegexOption.IGNORE_CASE)
private val ipv4Literal = Regex("(?:0|[1-9][0-9]{0,2})(?:\\.(?:0|[1-9][0-9]{0,2})){3}")
private val ipv6Literal = Regex("[0-9a-fA-F:.]+(?:%[a-zA-Z0-9_-]{1,32})?")

/** The regular Mac QR link may advertise several routes. Keep only its LAN candidates. */
internal fun parseLanPairQr(text: String): PairLink? {
    if (!text.startsWith("appshare://pair?", ignoreCase = true) || '#' in text) return null
    val link = try {
        PairLink.parse(text)
    } catch (_: IllegalArgumentException) {
        null // URLDecoder rejects broken percent escapes.
    } ?: return null

    val candidates = link.addresses.filter { (host, _) -> isLanName(host) || lanLiteral(host) != null }
    if (candidates.isEmpty()) {
        link.secret.fill(0)
        return null
    }
    return PairLink(link.macID, link.fingerprint, link.secret, link.name, link.port, candidates)
}

/** Resolve only .local names after consent and give TLS the exact approved numeric addresses. */
internal fun resolveLanPairAddresses(
    candidates: List<Pair<String, Int>>,
    resolve: (String) -> Array<InetAddress> = InetAddress::getAllByName,
): List<Pair<String, Int>> = candidates.flatMap { (host, port) ->
    val literal = lanLiteral(host)
    when {
        literal != null -> listOf(host to port)
        isLanName(host) -> {
            val resolved = try {
                resolve(host.trimEnd('.') + ".")
            } catch (_: UnknownHostException) {
                emptyArray()
            }
            if (resolved.any { !isLanAddress(it) }) emptyList()
            else resolved.mapNotNull { it.hostAddress }.map { it to port }
        }
        else -> emptyList()
    }
}.distinct()

private fun isLanName(host: String): Boolean = host.length <= 253 && localName.matches(host)

private fun lanLiteral(host: String): InetAddress? {
    if (!NetAddress.allowsDirect(host)) return null
    if (ipv4Literal.matches(host)) {
        val parts = host.split('.').map(String::toInt)
        if (parts.any { it > 255 }) return null
        return InetAddress.getByAddress(parts.map(Int::toByte).toByteArray()).takeIf(::isLanAddress)
    }
    if (':' !in host || !ipv6Literal.matches(host)) return null
    // Verify the network portion during parsing; a scope is applied only to the numeric dial.
    val literal = try {
        InetAddress.getByName(host.substringBefore('%'))
    } catch (_: UnknownHostException) {
        return null
    }
    return literal.takeIf(::isLanAddress)
}

private fun isLanAddress(address: InetAddress): Boolean {
    val host = address.hostAddress ?: return false
    if (!NetAddress.allowsDirect(host) || address.isMulticastAddress || address.isAnyLocalAddress) return false
    val bytes = address.address
    val uniqueLocal = bytes.size == 16 && (bytes[0].toInt() and 0xfe) == 0xfc
    return (address.isSiteLocalAddress && bytes.size == 4) || address.isLinkLocalAddress || uniqueLocal
}
