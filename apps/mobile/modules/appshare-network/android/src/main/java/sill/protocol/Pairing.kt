package sill.protocol

import java.io.IOException

/** A Mac this device has paired with: what the session pins and the TXT tag recognises. */
data class PairedMac(
    val macID: String,
    val name: String,
    /** SHA-256 of the Mac's SPKI, 32 bytes. */
    val fingerprint: ByteArray,
    /** 32 bytes; recognises the Mac's Bonjour tag. Null for a Mac that sent none. */
    val recognitionKey: ByteArray?,
    var lastHost: String? = null,
    var lastPort: Int? = null,
    /** Stable embedded peer id. A display name is never stored here. */
    var nodeID: String? = null,
) {
    fun toJson(): Map<String, Any?> = linkedMapOf(
        "macID" to macID, "name" to name, "fingerprint" to B64u.encode(fingerprint),
        "recognitionKey" to recognitionKey?.let { B64u.encode(it) },
        "lastHost" to lastHost, "lastPort" to lastPort, "nodeID" to nodeID,
    )

    override fun equals(other: Any?) = other is PairedMac && other.macID == macID
    override fun hashCode() = macID.hashCode()

    companion object {
        fun upsert(records: List<PairedMac>, mac: PairedMac, verifiedNode: Boolean): List<PairedMac> {
            val claimed = mac.nodeID?.takeIf { verifiedNode && EmbeddedIds.isStable(it) }
            return records.filter { it.macID != mac.macID }.map { other ->
                if (claimed != null && other.nodeID == claimed) other.copy(nodeID = null) else other
            } + mac
        }

        fun fromJson(m: Map<String, Any?>): PairedMac? {
            val fp = m.str("fingerprint")?.let { B64u.decode(it) } ?: return null
            if (fp.size != 32) return null
            val host = m.str("lastHost")
            val direct = host != null && NetAddress.allowsDirect(host)
            return PairedMac(
                macID = m.str("macID") ?: return null,
                name = m.str("name") ?: "Mac",
                fingerprint = fp,
                recognitionKey = m.str("recognitionKey")?.let { B64u.decode(it) }?.takeIf { it.size == 32 },
                lastHost = if (direct) host else null,
                lastPort = if (direct) m.long("lastPort")?.toInt() else null,
                nodeID = m.str("nodeID")?.takeIf { EmbeddedIds.isStable(it) },
            )
        }
    }
}

/** Kind 20, the Mac's answer to a pairing request (Remote.swift's PairResult). */
class PairResult(val raw: Map<String, Any?>) {
    val ok get() = raw.bool("ok") == true
    val proof get() = raw.str("proof")
    val macID get() = raw.str("macID")
    val name get() = raw.str("name")
    val recognitionKey get() = raw.str("recognitionKey")
    val reason get() = raw.str("reason")
    val triesLeft get() = raw.long("triesLeft")?.toInt()
    val retryAfter get() = raw.double("retryAfter")
    val method get() = raw.str("method")
    val message get() = raw.str("message")
    /** ok, after a request with `compare`: the Mac granted only once both people accepted the six digits. */
    val compared get() = raw.bool("compared") == true
    /** The middle of a typed code's PAKE: the Mac's message (Yb). */
    val pake get() = raw.str("pake")

    companion object {
        /** Not ok after a comparison: the Mac's person said no, or nobody answered in time. Comes with a message. */
        const val DECLINED = "declined"
        /** Not a refusal: the Mac's PAKE message; answer with the device's proof. */
        const val PAKE = "pake"
        const val SHOWN = "shown"
        const val OPEN_ON_MAC = "openOnMac"
        const val LOCKED = "locked"
        const val CODE = "code"
        const val CLOSED = "closed"
        const val EXPIRED = "expired"
        const val STOPPED = "stopped"
        const val BUSY = "busy"
    }
}

/**
 * The six digits both screens show before either side trusts the other (Pairing.swift's
 * PairingCompareCode). This phone works them out from the proof_M it expects; the Mac from the
 * proof_M it sends. Nothing about them goes over the wire.
 */
object PairingCompareCode {
    private const val LABEL = "appshare-pair-v1 compare"

    fun code(macProof: ByteArray): String {
        val d = Crypto.sha256(LABEL.toByteArray() + byteArrayOf(0) + macProof)
        var n = 0L
        for (i in 0 until 4) n = (n shl 8) or (d[i].toLong() and 0xFF)
        return (n % 1_000_000L).toString().padStart(6, '0')
    }

    /**
     * Whether a phone may save the Mac after a checked kind 20 ok: always for the QR, and for the typed code
     * (six digits, which an intercepted proof can be ground against) only when the Mac said both people compared.
     */
    fun deviceMaySave(method: String, compared: Boolean): Boolean = method != "code" || compared

    /** The tile rows the sheet draws: [size] digits per group, any remainder in a shorter last group. */
    fun tileGroups(code: String, size: Int = 3): List<String> =
        if (size < 1 || code.isEmpty()) listOf(code) else code.chunked(size)
}

/**
 * One pairing connection waiting on the comparison. [accept] sends Codes Match on it (kind 19,
 * Remote.swift's PairCompareAnswer); [decline] closes it, which the Mac reads as Don't Match and
 * saves nothing. Both block on the socket, so call them off the main thread. [refuse] only records
 * Don't Match and never blocks, so the tap can record it before any worker runs. A refusal wins
 * over an earlier Codes Match until the attempt's result is kept ([seal]); after that it is too late.
 */
class PairComparison internal constructor(
    val code: String,
    private val out: java.io.OutputStream,
    private val connection: java.io.Closeable,
    /** The typed code's PAKE confirmation (proof_D), sent with Codes Match. Null for the QR. */
    private val proof: ByteArray? = null,
) {
    private val state = Any()
    private val io = Any()
    private var sealed = false
    @Volatile var accepted = false
        private set
    @Volatile var declined = false
        private set

    fun accept() {
        synchronized(state) {
            if (accepted || declined || sealed) return
            accepted = true
        }
        synchronized(io) {
            if (declined) return
            try {
                val answer = linkedMapOf<String, Any?>("v" to 1, "accepted" to true)
                proof?.let { answer["proof"] = B64u.encode(it) }
                out.write(Wire.encodeJson(Kind.PAIR_REQUEST, answer))
                out.flush()
            } catch (_: IOException) {}
        }
    }

    /** Records Don't Match without touching the socket. False once the result was already kept. */
    fun refuse(): Boolean = synchronized(state) {
        if (sealed) return false
        declined = true
        true
    }

    fun decline() {
        refuse()
        try { connection.close() } catch (_: IOException) {}
    }

    /** Keeps the attempt's result unless Don't Match came first; no refusal counts after this. */
    internal fun seal(): Boolean = synchronized(state) {
        if (declined) return false
        sealed = true
        true
    }
}

/**
 * The pairing exchanges (docs/home-pairing-plan.md): one `appshare-pair/1` connection per request,
 * one kind 19 out and one kind 20 back, then the Mac closes it. With a comparison, a second kind 19
 * (Codes Match) may follow the first.
 */
object Pairing {
    class Failed(message: String) : IOException(message)

    /** This phone's person chose Don't Match, or the Mac said it compared when this person had not. Nothing was saved. */
    class Declined : IOException("The codes didn't match.")

    /** A typed code the Mac granted without the six-digit comparison (an older Mac): nothing saved. */
    const val UNCOMPARED = "Not paired: the Mac didn't compare the six digits. Update AppShare on your Mac, or scan its QR code instead."

    private const val REPLY_MS = 20_000
    /** The Mac holds its answer up to 60 s for both people to compare. */
    private const val COMPARE_REPLY_MS = 75_000

    class AskAnswer(val result: PairResult, val macFingerprint: ByteArray)

    /** The device's "pair me": the Mac opens its pairing window and answers `shown` (or why not). */
    fun ask(host: String, port: Int, identity: DeviceIdentity, deviceName: String, model: String?,
            pin: ByteArray? = null): AskAnswer {
        val (r, fp) = exchange(host, port, identity, pin, request("ask", "", deviceName, model))
        return AskAnswer(r, fp)
    }

    /** The device's Cancel of an ask it made: the Mac closes the window it opened. */
    fun cancel(host: String, port: Int, identity: DeviceIdentity, deviceName: String, model: String?, pin: ByteArray?) {
        try { exchange(host, port, identity, pin, request("cancel", "", deviceName, model)) } catch (_: Exception) {}
    }

    /**
     * Pairs with the 6 typed digits, pinned to [pin] (the key the ask saw) when known. Returns the
     * paired Mac once its proof checks, else throws [Failed] with the Mac's reason, or returns the
     * refusal so the caller can show tries left.
     */
    fun pairWithCode(host: String, port: Int, identity: DeviceIdentity, deviceName: String, model: String?,
                     code: String, pin: ByteArray?, compare: ((PairComparison) -> Unit)? = null): Pair<PairedMac?, PairResult> {
        val conn = Tls.connect(host, port, identity, Tls.PAIRING_ALPN, pin)
        conn.socket.use { s ->
            val macFp = conn.macFingerprint ?: throw Failed("no Mac key")
            return proveCode(s, code, macFp, identity, deviceName, model, compare)
        }
    }

    /**
     * Pairs with a `appshare://pair` link (the Mac's QR code), pinned to the link's key.
     * [persist] runs after the Mac's proof checked and before the one-use secret is
     * finished: a throw releases the secret and reports no success.
     */
    fun pairWithLink(host: String, port: Int, identity: DeviceIdentity, deviceName: String, model: String?,
                     link: PairLink, compare: ((PairComparison) -> Unit)? = null,
                     persist: ((PairedMac) -> Unit)? = null): Pair<PairedMac?, PairResult> {
        if (!NetAddress.allowsDirect(host)) throw Failed("no local path")
        return redeeming(link.secret, persist) {
            val conn = Tls.connect(host, port, identity, Tls.PAIRING_ALPN, link.fingerprint)
            conn.socket.use { s ->
                val macFp = conn.macFingerprint ?: throw Failed("no Mac key")
                if (!Crypto.equal(macFp, link.fingerprint)) throw Failed("The Mac's key does not match the code.")
                prove(s, "qr", link.secret, macFp, identity, deviceName, model, compare)
            }
        }
    }

    /**
     * Embedded QR pairing. [bridge] is one fresh dial. This opens 127.0.0.1, writes the 32 proof
     * bytes, checks [PairLink.fingerprint] during TLS, and only then sends the HMAC of [PairLink.secret].
     * The caller releases [bridge]. This method does not.
     */
    fun pairWithLink(bridge: NetBridge, identity: DeviceIdentity, deviceName: String, model: String?,
                     link: PairLink, compare: ((PairComparison) -> Unit)? = null,
                     persist: ((PairedMac) -> Unit)? = null,
                     beforeSend: (() -> Unit)? = null,
                     onRawSocket: ((java.net.Socket) -> Unit)? = null,
                     handshakeTimeoutMs: Int = Tls.EMBEDDED_HANDSHAKE_MS): Pair<PairedMac?, PairResult> {
        return redeeming(link.secret, persist) {
            val raw = LoopbackDial.open(bridge.port, bridge.proof, handshakeTimeoutMs)
            try {
                // Ownership hook: the attempt registers the one socket it owns
                // before TLS, so a cancel can close it.
                onRawSocket?.invoke(raw)
                val conn = Tls.handshake(raw, identity, Tls.PAIRING_ALPN, link.fingerprint, handshakeTimeoutMs)
                conn.socket.use { s ->
                    val macFp = conn.macFingerprint ?: throw Failed("no Mac key")
                    if (!Crypto.equal(macFp, link.fingerprint)) throw Failed("The Mac's key does not match the code.")
                    prove(s, "qr", link.secret, macFp, identity, deviceName, model, compare, beforeSend)
                }
            } catch (e: Exception) {
                try { raw.close() } catch (_: Exception) {}
                throw e
            }
        }
    }

    /**
     * One scan of a QR secret. A second call while this one is in progress, or after it saved a
     * Mac, throws. A failure releases the secret so the same code can try its next address.
     * Codes Match is unchanged: [prove] still waits for it, and a Mac is saved only when it agrees.
     * [persist] runs before the secret is finished, so a storage failure leaves the secret
     * releasable (the Mac may still have consumed it; a retry is refused by the Mac, not here).
     */
    private fun redeeming(secret: ByteArray, persist: ((PairedMac) -> Unit)? = null,
                          body: () -> Pair<PairedMac?, PairResult>): Pair<PairedMac?, PairResult> {
        if (!OneUsePairCode.claim(secret)) throw Failed("That code was already used.")
        try {
            val result = body()
            val mac = result.first
            if (mac != null && persist != null) persist(mac)
            OneUsePairCode.finish(secret, mac != null)
            return result
        } catch (e: Exception) {
            OneUsePairCode.finish(secret, false)
            throw e
        }
    }

    /** One embedded ask. The caller releases [bridge]. */
    fun ask(bridge: NetBridge, identity: DeviceIdentity, deviceName: String, model: String?): AskAnswer {
        val (r, fp) = exchangeBridge(bridge, identity, null, request("ask", "", deviceName, model))
        return AskAnswer(r, fp)
    }

    /** One embedded cancel. The caller releases [bridge]. */
    fun cancel(bridge: NetBridge, identity: DeviceIdentity, deviceName: String, model: String?, pin: ByteArray?) {
        try { exchangeBridge(bridge, identity, pin, request("cancel", "", deviceName, model)) } catch (_: Exception) {}
    }

    /** One embedded typed-code pair. The pin is checked before the code proof is sent. The caller releases [bridge]. */
    fun pairWithCode(bridge: NetBridge, identity: DeviceIdentity, deviceName: String, model: String?,
                     code: String, pin: ByteArray?, compare: ((PairComparison) -> Unit)? = null): Pair<PairedMac?, PairResult> {
        val raw = LoopbackDial.open(bridge.port, bridge.proof, Tls.EMBEDDED_HANDSHAKE_MS)
        try {
            val conn = Tls.handshake(raw, identity, Tls.PAIRING_ALPN, pin, Tls.EMBEDDED_HANDSHAKE_MS)
            conn.socket.use { s ->
                val macFp = conn.macFingerprint ?: throw Failed("no Mac key")
                return proveCode(s, code, macFp, identity, deviceName, model, compare)
            }
        } catch (e: Exception) {
            try { raw.close() } catch (_: Exception) {}
            throw e
        }
    }

    /**
     * Sends proof_D. With [compare], the request asks for the comparison, [compare] gets the six
     * digits from the proof_M this phone expects and the line to answer on, and the Mac's answer
     * may take up to a minute. Don't Match ends in [Declined], never in a saved Mac.
     */
    internal fun prove(s: java.net.Socket, method: String, key: ByteArray, macFp: ByteArray, identity: DeviceIdentity,
                      deviceName: String, model: String?, compare: ((PairComparison) -> Unit)?,
                      beforeSend: (() -> Unit)? = null): Pair<PairedMac?, PairResult> {
        val out = s.getOutputStream()
        val proof = PairingProof.deviceProof(key, identity.fingerprint, macFp)
        try {
            // The ownership gate re-checks the attempt immediately before proof_D leaves.
            beforeSend?.invoke()
            out.write(Wire.encodeJson(Kind.PAIR_REQUEST, requestMap(method, B64u.encode(proof), deviceName, model, compare != null)))
            out.flush()
        } finally {
            proof.fill(0)
        }
        val line = compare?.let {
            PairComparison(PairingCompareCode.code(PairingProof.macProof(key, macFp, identity.fingerprint)), out, s).also(it)
        }
        val r = try {
            readResult(s, if (line != null) COMPARE_REPLY_MS else REPLY_MS)
        } catch (e: IOException) {
            if (line?.declined == true) throw Declined()
            throw e
        }
        return settle(r, line, method) { finish(r, key, macFp, identity) } to r
    }

    /**
     * The typed code's exchange (PairingPAKE): Ya out, the Mac's Yb back, the six digits, then
     * Codes Match with the device's proof. No key is derived from the six digits, so an
     * intercepted transcript cannot be ground against them offline.
     */
    internal fun proveCode(s: java.net.Socket, code: String, macFp: ByteArray, identity: DeviceIdentity,
                           deviceName: String, model: String?, compare: ((PairComparison) -> Unit)?): Pair<PairedMac?, PairResult> {
        val out = s.getOutputStream()
        val start = PairingPAKE.deviceStart(code, identity.fingerprint, macFp) ?: throw Failed("The code could not start the exchange.")
        out.write(Wire.encodeJson(Kind.PAIR_REQUEST,
            requestMap("code", "", deviceName, model, compare != null, B64u.encode(start.message))))
        out.flush()
        val first = readResult(s, REPLY_MS)
        if (first.ok || first.reason != PairResult.PAKE) return null to first
        val macMessage = first.pake?.let { B64u.decode(it) } ?: throw Failed("The Mac sent no PAKE message.")
        val fin = PairingPAKE.deviceFinish(start, macMessage) ?: throw Failed("The Mac's PAKE message does not check.")
        val line = compare?.let { PairComparison(fin.compareCode, out, s, fin.deviceProof).also(it) }
        val r = try {
            readResult(s, if (line != null) COMPARE_REPLY_MS else REPLY_MS)
        } catch (e: IOException) {
            if (line?.declined == true) throw Declined()
            throw e
        }
        return settle(r, line, "code") { finish(r, fin.macProof, macFp) } to r
    }

    /**
     * Runs one pairing [attempt] whose comparison a sheet answers. [show] gets the line once the
     * request is out. When the attempt ends, [onMain] runs [end] and the keep decision together on
     * the thread that handles the sheet's taps and waits for them, so a Don't Match tapped before
     * the sheet closed always wins, even when the Mac's grant arrived before the decline worker ran.
     */
    fun <T> withComparison(attempt: ((PairComparison) -> Unit) -> T, show: (PairComparison) -> Unit,
                           end: (PairComparison) -> Unit, onMain: (() -> Unit) -> Unit): T {
        var shown: PairComparison? = null
        val result = try {
            attempt { line -> shown = line; show(line) }
        } catch (e: Exception) {
            shown?.let { line -> onMain { end(line) } }
            throw e
        }
        val line = shown ?: return result
        var kept = false
        onMain { kept = line.seal(); end(line) }
        if (!kept) throw Declined()
        return result
    }

    /**
     * What a kind 20 saves once a comparison may be in play: nothing after this person's Don't
     * Match, nothing for a `compared` this person never accepted, nothing for a typed code the Mac
     * granted without comparing ([PairingCompareCode.deviceMaySave]), else what [save] proves. A QR
     * pairing with a Mac that did not compare (an older one) is saved as before.
     */
    internal fun settle(r: PairResult, line: PairComparison?, method: String, save: () -> PairedMac?): PairedMac? {
        if (line?.declined == true) throw Declined()
        if (r.ok && r.compared && line?.accepted != true) throw Declined()
        if (r.ok && !PairingCompareCode.deviceMaySave(method, r.compared)) throw Failed(UNCOMPARED)
        return save()
    }

    private fun finish(r: PairResult, key: ByteArray, macFp: ByteArray, identity: DeviceIdentity): PairedMac? {
        if (!r.ok) return null
        return finish(r, PairingProof.macProof(key, macFp, identity.fingerprint), macFp)
    }

    /** The Mac's proof checked against the one this device computed (the typed code's PAKE). */
    private fun finish(r: PairResult, want: ByteArray, macFp: ByteArray): PairedMac? {
        if (!r.ok) return null
        val got = r.proof?.let { B64u.decode(it) } ?: throw Failed("The Mac sent no proof.")
        if (!Crypto.equal(got, want)) throw Failed("The Mac's proof does not check.")
        if (r.macID != MacId.make(macFp)) throw Failed("The Mac's ID does not match its key.")
        // The host always names itself and sends its recognition key with a grant
        // (RemoteAccess.swift at 612a9efd). A malformed or missing one would leave a
        // record that cannot be recognized later, so it is refused before saving.
        val name = SafeText.label(r.name ?: "")
        if (name.isBlank()) throw Failed("The Mac did not name itself.")
        val recognitionKey = r.recognitionKey?.let { B64u.decode(it) }?.takeIf { it.size == 32 }
            ?: throw Failed("The Mac did not identify itself.")
        return PairedMac(
            macID = r.macID!!,
            name = name,
            fingerprint = macFp,
            recognitionKey = recognitionKey,
        )
    }

    private fun request(method: String, proof: String, name: String, model: String?) =
        requestMap(method, proof, name, model)

    internal fun requestMap(method: String, proof: String, name: String, model: String?, compare: Boolean = false,
                            pake: String? = null): Map<String, Any?> {
        val m = linkedMapOf<String, Any?>("v" to 1, "method" to method, "proof" to proof, "name" to name.take(64))
        if (model != null) m["model"] = model
        if (compare) m["compare"] = true
        if (pake != null) m["pake"] = pake
        return m
    }

    private fun exchange(host: String, port: Int, identity: DeviceIdentity, pin: ByteArray?,
                         req: Map<String, Any?>): Pair<PairResult, ByteArray> {
        if (!NetAddress.allowsDirect(host)) throw Failed("no local path")
        val conn = Tls.connect(host, port, identity, Tls.PAIRING_ALPN, pin)
        return writeExchange(conn, req)
    }

    private fun exchangeBridge(bridge: NetBridge, identity: DeviceIdentity, pin: ByteArray?,
                               req: Map<String, Any?>): Pair<PairResult, ByteArray> {
        val raw = LoopbackDial.open(bridge.port, bridge.proof, Tls.EMBEDDED_HANDSHAKE_MS)
        try {
            val conn = Tls.handshake(raw, identity, Tls.PAIRING_ALPN, pin, Tls.EMBEDDED_HANDSHAKE_MS)
            return writeExchange(conn, req)
        } catch (e: Exception) {
            try { raw.close() } catch (_: Exception) {}
            throw e
        }
    }

    private fun writeExchange(conn: Tls.Connection, req: Map<String, Any?>): Pair<PairResult, ByteArray> {
        conn.socket.use { s ->
            s.getOutputStream().write(Wire.encodeJson(Kind.PAIR_REQUEST, req))
            s.getOutputStream().flush()
            return readResult(s, REPLY_MS) to (conn.macFingerprint ?: throw Failed("no Mac key"))
        }
    }

    private fun readResult(s: java.net.Socket, timeoutMs: Int): PairResult {
        s.soTimeout = timeoutMs
        val m = MessageReader(s.getInputStream()).next() ?: throw Failed("The Mac closed the connection.")
        if (m.kind != Kind.PAIR_RESULT) throw Failed("The Mac answered with kind ${m.kind}.")
        val map = Json.parseObject(m.payload) ?: throw Failed("The Mac's answer did not parse.")
        return PairResult(map)
    }

    /** What to tell the person about a refusal. */
    fun describe(r: PairResult, macName: String): String {
        r.message?.takeIf { it.isNotBlank() && r.reason !in known }?.let { return it.take(300) }
        return when (r.reason) {
            PairResult.CODE -> r.triesLeft?.let { "That code didn't match. $it ${if (it == 1) "try" else "tries"} left." }
                ?: "That code didn't match."
            PairResult.CLOSED -> "$macName isn't showing a pairing code. Choose Pair Device… in the AppShare menu on the Mac, or tap the Mac again."
            PairResult.EXPIRED -> "The code on $macName expired. Tap the Mac to get a new one."
            PairResult.STOPPED -> "$macName stopped pairing after too many wrong codes. Try again in a few minutes."
            PairResult.BUSY -> r.retryAfter?.let { "Wait ${maxOf(1, Math.ceil(it).toInt())} s, then try the code again." }
                ?: "$macName is busy. Wait a few seconds, then try again."
            PairResult.OPEN_ON_MAC -> "Open AppShare on $macName, then tap it again."
            PairResult.LOCKED -> "Unlock $macName, then tap it again."
            else -> "$macName refused to pair (${r.reason ?: "no reason"})."
        }
    }

    private val known = setOf(PairResult.CODE, PairResult.CLOSED, PairResult.EXPIRED, PairResult.STOPPED,
        PairResult.BUSY, PairResult.SHOWN, PairResult.OPEN_ON_MAC, PairResult.LOCKED)
}

/** The QR code's content: `appshare://pair?v=1&m=<macID>&k=<fp>&s=<secret>&n=<name>&p=<port>&a=<address>…`. */
class PairLink(val macID: String, val fingerprint: ByteArray, val secret: ByteArray, val name: String,
               val port: Int, val addresses: List<Pair<String, Int>>) {
    companion object {
        fun parse(text: String): PairLink? {
            val t = text.trim()
            val lower = t.lowercase()
            // network-pair is an embedded invitation, not this LAN link.
            if (lower.startsWith("appshare://network-pair")) return null
            if (!lower.startsWith("appshare://pair?")) return null
            val query = t.substringAfter('?')
            val q = HashMap<String, MutableList<String>>()
            for (part in query.split('&')) {
                if (part.isEmpty()) continue
                val k = java.net.URLDecoder.decode(part.substringBefore('='), "UTF-8")
                val v = java.net.URLDecoder.decode(part.substringAfter('=', ""), "UTF-8")
                q.getOrPut(k) { ArrayList() }.add(v)
            }
            fun one(k: String) = q[k]?.singleOrNull()
            if (one("v") != "1") return null
            val k = one("k")?.let { B64u.decode(it) } ?: return null
            val s = one("s")?.let { B64u.decode(it) } ?: return null
            if (k.size != 32 || s.size != 16) return null
            val m = one("m") ?: return null
            if (m != MacId.make(k)) return null
            val p = one("p")?.toIntOrNull() ?: return null
            if (p !in 1..65535) return null
            val name = SafeText.label(one("n") ?: "").ifEmpty { "Mac" }
            val addresses = (q["a"] ?: emptyList()).take(5).mapNotNull { Address.parse(it, p) }
            return PairLink(m, k, s, name, p, addresses)
        }
    }
}
