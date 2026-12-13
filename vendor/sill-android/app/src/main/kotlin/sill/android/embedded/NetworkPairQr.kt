package sill.android.embedded

import sill.protocol.DeviceIdentity
import sill.protocol.EmbeddedController
import sill.protocol.MacId
import sill.protocol.NetError
import sill.protocol.PairComparison
import sill.protocol.PairLink
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import sill.protocol.TokenProof

/** A one-use, address-free invitation for the selected AppShare Network Mac. */
internal class NetworkPairQr private constructor(
    val nodeID: String,
    private val fingerprint: ByteArray,
    private var secret: ByteArray?,
) : AutoCloseable {
    private val macID = MacId.make(fingerprint)

    fun pair(
        selectedNodeID: String,
        controller: EmbeddedController,
        identity: DeviceIdentity,
        deviceName: String,
        model: String?,
        compare: ((PairComparison) -> Unit)? = null,
    ): Pair<PairedMac?, PairResult> {
        val key = takeSecret() ?: throw NetError("no-path")
        try {
            val status = controller.snapshot
            val peer = status.peers.singleOrNull { it.id == selectedNodeID }
            if (selectedNodeID != nodeID || status.state != "running" || peer?.online != true) {
                throw NetError("no-path")
            }

            // The engine checks exact node, current ownership and eligibility on every dial.
            val bridge = controller.dial(nodeID) ?: throw NetError("no-path")
            try {
                val link = PairLink(macID, fingerprint, key, peer.name, bridge.port, emptyList())
                return Pairing.pairWithLink(bridge, identity, deviceName, model, link, compare)
            } finally {
                bridge.wipe()
                controller.release(bridge.handle)
            }
        } finally {
            key.fill(0)
        }
    }

    override fun close() {
        takeSecret()?.fill(0)
    }

    @Synchronized
    private fun takeSecret(): ByteArray? = secret.also { secret = null }

    companion object {
        private const val PREFIX = "appshare://network-pair?"
        private const val MAX_LENGTH = 302
        private val nodeFormat = Regex("[A-Za-z0-9_-]{1,128}")
        private val fields = setOf("v", "node", "pin", "secret")

        fun parse(text: String): NetworkPairQr? {
            if (text.length > MAX_LENGTH || !text.startsWith(PREFIX)) return null
            val query = mutableMapOf<String, String>()
            for (part in text.substring(PREFIX.length).split('&')) {
                val separator = part.indexOf('=')
                if (separator < 1) return null
                val name = part.substring(0, separator)
                if (name !in fields || query.put(name, part.substring(separator + 1)) != null) return null
            }
            if (query["v"] != "1") return null
            val nodeID = query["node"]?.takeIf(nodeFormat::matches) ?: return null
            val fingerprint = TokenProof.decode(query["pin"]) ?: return null
            val secret = TokenProof.decode(query["secret"]) ?: return null
            return NetworkPairQr(nodeID, fingerprint, secret)
        }
    }
}
