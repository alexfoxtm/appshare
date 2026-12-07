package sill.protocol

import java.io.ByteArrayInputStream
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.X509EncodedKeySpec
import java.util.Base64

/**
 * Phone approval for sudo. The phone signs one challenge.
 * This process never stores, types, logs, or sends the Mac password.
 */
object ApprovalPolicy {
    const val typesMacPassword = false
    const val passwordFallbackImplemented = false
    const val minTimeoutMs = 10_000L
    const val maxTimeoutMs = 60_000L
    const val skewMs = 120_000L
    const val maxChallenge = 8192
    const val maxFrame = 12288
    const val maxTLV = 512
    const val maxRequestedBy = 8
    const val headerLength = 173
    const val enrollLength = 131
    const val spkiLength = 91
    const val signatureMax = 128
    const val attestationMax = 4096
    const val ratePerMinute = 6
    const val purposeSudo = 1
    const val purposeRight = 2
    const val modulePath = "/usr/local/libexec/appshare/pam_appshare.so"
    const val sudoLocalLine = "auth sufficient /usr/local/libexec/appshare/pam_appshare.so"
    const val enrollRight = "dev.appshare.approval.enroll"
    val approveDomain = "AppShare-Approve-v1\u0000".toByteArray(Charsets.UTF_8)
    val enrollDomain = "AppShare-Enroll-v1\u0000".toByteArray(Charsets.UTF_8)
    val p256Prefix = byteArrayOf(
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86.toByte(), 0x48, 0xce.toByte(), 0x3d, 0x02, 0x01,
        0x06, 0x08, 0x2a, 0x86.toByte(), 0x48, 0xce.toByte(), 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
    )
    val installComponents = listOf("/", "usr", "local", "libexec", "appshare", "pam_appshare.so")
}

object ApprovalKeyPolicy {
    const val passcodeFallback = false
    const val biometryCurrentSet = true
    const val strongBoxRequired = true
    const val biometricStrong = true
    const val deviceCredentialAllowed = false
    const val invalidatedByEnrollment = true
    const val unlockedDeviceRequired = true
    const val authTimeoutSeconds = 0
    const val androidAliasPrefix = "dev.appshare.android.approval-key."
}

enum class ApprovalOutcome { approved, declined, timeout, noApprover, locked, error }

sealed class ApprovalDecision {
    data object Allow : ApprovalDecision()
    data class Ignore(val outcome: ApprovalOutcome) : ApprovalDecision()
}

data class ApprovalPosture(val readingUnlocked: Boolean, val ssh: Boolean, val consoleUID: Long?, val requestUID: Long) {
    val allows: Boolean get() = readingUnlocked && !ssh && consoleUID == requestUID
}

data class ApprovalFacts(
    val parsed: Boolean,
    val purpose: Int,
    val serviceIsSudo: Boolean,
    val issuedAt: Long,
    val expiresAt: Long,
    val now: Long,
    val nonceMatch: Boolean,
    val signatureOK: Boolean,
    val postureOK: Boolean,
    val enrolled: Boolean,
    val rateOK: Boolean,
    val outstanding: Boolean,
)

object ApprovalGate {
    fun decide(facts: ApprovalFacts): ApprovalDecision {
        if (!facts.postureOK) return ApprovalDecision.Ignore(ApprovalOutcome.locked)
        if (!facts.enrolled) return ApprovalDecision.Ignore(ApprovalOutcome.noApprover)
        if (!facts.parsed || facts.purpose != ApprovalPolicy.purposeSudo || !facts.serviceIsSudo) {
            return ApprovalDecision.Ignore(ApprovalOutcome.error)
        }
        if (facts.outstanding || !facts.rateOK) return ApprovalDecision.Ignore(ApprovalOutcome.error)
        val window = facts.expiresAt - facts.issuedAt
        val windowOK = facts.expiresAt >= facts.issuedAt && window >= ApprovalPolicy.minTimeoutMs && window <= ApprovalPolicy.maxTimeoutMs
        if (!windowOK || facts.now < facts.issuedAt) return ApprovalDecision.Ignore(ApprovalOutcome.error)
        if (facts.now > facts.expiresAt) return ApprovalDecision.Ignore(ApprovalOutcome.timeout)
        if (!facts.nonceMatch || !facts.signatureOK) return ApprovalDecision.Ignore(ApprovalOutcome.error)
        return ApprovalDecision.Allow
    }
}

enum class ApprovalPathKind { MISSING, DIRECTORY, FILE, SYMLINK }

data class ApprovalPathFact(val uid: Long, val mode: Int, val kind: ApprovalPathKind)

object ApprovalPath {
    fun allows(facts: List<ApprovalPathFact>): Boolean {
        if (facts.size != ApprovalPolicy.installComponents.size) return false
        facts.forEachIndexed { index, fact ->
            if (fact.uid != 0L || (fact.mode and 18) != 0) return false
            if (fact.kind == ApprovalPathKind.MISSING || fact.kind == ApprovalPathKind.SYMLINK) return false
            val want = if (index == facts.lastIndex) ApprovalPathKind.FILE else ApprovalPathKind.DIRECTORY
            if (fact.kind != want) return false
        }
        return true
    }
}

object ApprovalSudoLocal {
    const val begin = "# BEGIN AppShare"
    const val endMark = "# END AppShare"
    val block = "$begin\n${ApprovalPolicy.sudoLocalLine}\n$endMark\n"

    fun insert(text: String): String? = rewrite(text, block)
    fun remove(text: String): String? = rewrite(text, "")

    private sealed class Region {
        data object Absent : Region()
        data class Span(val start: Int, val end: Int) : Region()
    }

    private fun rewrite(text: String, replacement: String): String? {
        return when (val found = region(text) ?: return null) {
            Region.Absent -> when {
                replacement.isEmpty() -> text
                text.isEmpty() -> block
                text.endsWith("\n") -> text + block
                else -> text + "\n" + block
            }
            is Region.Span -> text.substring(0, found.start) + replacement + text.substring(found.end)
        }
    }

    private fun region(text: String): Region? {
        val begins = occurrences(text, begin)
        val ends = occurrences(text, endMark)
        if (begins.size > 1 || ends.size > 1 || begins.size != ends.size) return null
        val start = begins.firstOrNull() ?: return Region.Absent
        val end = ends.first()
        if (end < start) return null
        var after = end + endMark.length
        if (after < text.length && text[after] == '\n') after += 1
        return Region.Span(start, after)
    }

    private fun occurrences(text: String, needle: String): List<Int> {
        val found = ArrayList<Int>()
        var from = 0
        while (from <= text.length) {
            val at = text.indexOf(needle, from)
            if (at < 0) break
            found.add(at)
            from = at + needle.length
        }
        return found
    }
}

object ApprovalEscape {
    fun escape(raw: ByteArray): ByteArray? {
        val out = ArrayList<Byte>(raw.size)
        val hex = "0123456789abcdef".toByteArray(Charsets.US_ASCII)
        for (byte in raw) {
            val value = byte.toInt() and 0xff
            if (value == 0x5c) {
                out.add(0x5c)
                out.add(0x5c)
            } else if (value < 0x20 || value == 0x7f) {
                out.add(0x5c)
                out.add('x'.code.toByte())
                out.add(hex[value shr 4])
                out.add(hex[value and 0x0f])
            } else {
                out.add(byte)
            }
            if (out.size > ApprovalPolicy.maxTLV) return null
        }
        val escaped = out.toByteArray()
        if (escaped.size > ApprovalPolicy.maxTLV || !unescape(escaped).contentEquals(raw)) return null
        return escaped
    }

    fun unescape(escaped: ByteArray): ByteArray? {
        if (escaped.size > ApprovalPolicy.maxTLV) return null
        val out = ArrayList<Byte>()
        var index = 0
        while (index < escaped.size) {
            val byte = escaped[index].toInt() and 0xff
            if (byte != 0x5c) {
                out.add(escaped[index])
                index += 1
                continue
            }
            if (index + 1 >= escaped.size) return null
            val next = escaped[index + 1].toInt() and 0xff
            if (next == 0x5c) {
                out.add(0x5c)
                index += 2
                continue
            }
            if (next != 'x'.code || index + 3 >= escaped.size) return null
            val hi = hexValue(escaped[index + 2]) ?: return null
            val lo = hexValue(escaped[index + 3]) ?: return null
            val value = (hi shl 4) or lo
            if (!(value < 0x20 || value == 0x7f)) return null
            out.add(value.toByte())
            index += 4
        }
        val plain = out.toByteArray()
        if (plain.size > ApprovalPolicy.maxTLV || !validUtf8(plain)) return null
        return plain
    }

    private fun hexValue(byte: Byte): Int? {
        val value = byte.toInt() and 0xff
        return when (value) {
            in '0'.code..'9'.code -> value - '0'.code
            in 'a'.code..'f'.code -> value - 'a'.code + 10
            else -> null
        }
    }

    fun validUtf8(data: ByteArray): Boolean {
        var index = 0
        while (index < data.size) {
            val byte = data[index].toInt() and 0xff
            val need: Int
            val min: Int
            val start: Int
            when {
                byte < 0x80 -> { index += 1; continue }
                byte and 0xe0 == 0xc0 -> { need = 2; min = 0x80; start = byte and 0x1f }
                byte and 0xf0 == 0xe0 -> { need = 3; min = 0x800; start = byte and 0x0f }
                byte and 0xf8 == 0xf0 -> { need = 4; min = 0x10000; start = byte and 0x07 }
                else -> return false
            }
            if (index + need > data.size) return false
            var point = start
            for (step in 1 until need) {
                val cont = data[index + step].toInt() and 0xff
                if (cont and 0xc0 != 0x80) return false
                point = (point shl 6) or (cont and 0x3f)
            }
            if (point < min || point > 0x10ffff || point in 0xd800..0xdfff) return false
            index += need
        }
        return true
    }
}

data class ApproveChallenge(
    val purpose: Int,
    val macFingerprint: ByteArray,
    val devicePin: ByteArray,
    val approvalFingerprint: ByteArray,
    val nonce: ByteArray,
    val issuedAt: Long,
    val expiresAt: Long,
    val uid: Long,
    val pid: Long,
    val service: String,
    val user: String,
    val targetUser: String,
    val tty: String,
    val command: String,
    val requestedBy: List<String>,
)

data class EnrollChallenge(
    val macFingerprint: ByteArray,
    val devicePin: ByteArray,
    val nonce: ByteArray,
    val issuedAt: Long,
    val expiresAt: Long,
)

enum class ApprovalOp(val wire: Int) {
    REQUEST(1), APPROVE(2), DECLINE(3), CANCEL(4), ENROLL_BEGIN(5), ENROLL_KEY(6);
    companion object {
        fun from(value: Int) = entries.firstOrNull { it.wire == value }
    }
}

data class ApprovalFrame(val op: ApprovalOp, val requestID: ByteArray, val body: ByteArray)

object ApprovalCodec {
    fun encodeApprove(challenge: ApproveChallenge): ByteArray? {
        if (challenge.macFingerprint.size != 32 || challenge.devicePin.size != 32 ||
            challenge.approvalFingerprint.size != 32 || challenge.nonce.size != 32) return null
        if (challenge.purpose != ApprovalPolicy.purposeSudo && challenge.purpose != ApprovalPolicy.purposeRight) return null
        if (challenge.requestedBy.size > ApprovalPolicy.maxRequestedBy) return null
        val service = field(1, challenge.service) ?: return null
        val user = field(2, challenge.user) ?: return null
        val target = field(3, challenge.targetUser) ?: return null
        val tty = field(4, challenge.tty) ?: return null
        val command = field(5, challenge.command) ?: return null
        val out = ArrayList<Byte>()
        out.addAll(ApprovalPolicy.approveDomain)
        out.add(challenge.purpose.toByte())
        out.addAll(challenge.macFingerprint)
        out.addAll(challenge.devicePin)
        out.addAll(challenge.approvalFingerprint)
        out.addAll(challenge.nonce)
        out.addAll(u64(challenge.issuedAt))
        out.addAll(u64(challenge.expiresAt))
        out.addAll(u32(challenge.uid))
        out.addAll(u32(challenge.pid))
        out.addAll(service)
        out.addAll(user)
        out.addAll(target)
        out.addAll(tty)
        out.addAll(command)
        for (name in challenge.requestedBy) out.addAll(field(6, name) ?: return null)
        if (out.size > ApprovalPolicy.maxChallenge) return null
        return out.toByteArray()
    }

    fun parseApprove(data: ByteArray): ApproveChallenge? {
        if (data.size < ApprovalPolicy.headerLength || data.size > ApprovalPolicy.maxChallenge) return null
        if (!data.copyOfRange(0, ApprovalPolicy.approveDomain.size).contentEquals(ApprovalPolicy.approveDomain)) return null
        val purpose = data[20].toInt() and 0xff
        if (purpose != ApprovalPolicy.purposeSudo && purpose != ApprovalPolicy.purposeRight) return null
        val mac = data.copyOfRange(21, 53)
        val pin = data.copyOfRange(53, 85)
        val approval = data.copyOfRange(85, 117)
        val nonce = data.copyOfRange(117, 149)
        val issued = readU64(data, 149) ?: return null
        val expires = readU64(data, 157) ?: return null
        val uid = readU32(data, 165) ?: return null
        val pid = readU32(data, 169) ?: return null
        val fields = HashMap<Int, MutableList<String>>()
        val seen = IntArray(7)
        var offset = ApprovalPolicy.headerLength
        while (offset < data.size) {
            if (offset + 3 > data.size) return null
            val type = data[offset].toInt() and 0xff
            val length = readU16(data, offset + 1) ?: return null
            if (type !in 1..6 || length > ApprovalPolicy.maxTLV) return null
            val start = offset + 3
            if (start + length > data.size) return null
            val plain = ApprovalEscape.unescape(data.copyOfRange(start, start + length)) ?: return null
            val text = String(plain, Charsets.UTF_8)
            seen[type] += 1
            if (type < 6 && seen[type] != 1) return null
            if (type == 6 && seen[6] > ApprovalPolicy.maxRequestedBy) return null
            fields.getOrPut(type) { ArrayList() }.add(text)
            offset = start + length
        }
        if (offset != data.size) return null
        for (type in 1..5) if (seen[type] != 1) return null
        val service = fields[1]?.firstOrNull() ?: return null
        if (purpose == ApprovalPolicy.purposeSudo && service != "sudo") return null
        return ApproveChallenge(
            purpose, mac, pin, approval, nonce, issued, expires, uid, pid, service,
            fields[2]!!.first(), fields[3]!!.first(), fields[4]!!.first(), fields[5]!!.first(),
            fields[6] ?: emptyList(),
        )
    }

    fun encodeEnroll(challenge: EnrollChallenge): ByteArray? {
        if (challenge.macFingerprint.size != 32 || challenge.devicePin.size != 32 || challenge.nonce.size != 32) return null
        val out = ArrayList<Byte>()
        out.addAll(ApprovalPolicy.enrollDomain)
        out.addAll(challenge.macFingerprint)
        out.addAll(challenge.devicePin)
        out.addAll(challenge.nonce)
        out.addAll(u64(challenge.issuedAt))
        out.addAll(u64(challenge.expiresAt))
        val bytes = out.toByteArray()
        return if (bytes.size == ApprovalPolicy.enrollLength) bytes else null
    }

    fun encodeFrame(op: ApprovalOp, requestID: ByteArray, body: ByteArray): ByteArray? {
        if (requestID.size != 8 || 9 + body.size > ApprovalPolicy.maxFrame) return null
        if (op == ApprovalOp.APPROVE && (body.isEmpty() || body.size > ApprovalPolicy.signatureMax)) return null
        if ((op == ApprovalOp.DECLINE || op == ApprovalOp.CANCEL) && body.isNotEmpty()) return null
        return byteArrayOf(op.wire.toByte()) + requestID + body
    }

    fun parseEnroll(data: ByteArray): EnrollChallenge? {
        if (data.size != ApprovalPolicy.enrollLength) return null
        if (!data.copyOfRange(0, ApprovalPolicy.enrollDomain.size).contentEquals(ApprovalPolicy.enrollDomain)) return null
        return EnrollChallenge(
            data.copyOfRange(19, 51),
            data.copyOfRange(51, 83),
            data.copyOfRange(83, 115),
            readU64(data, 115) ?: return null,
            readU64(data, 123) ?: return null,
        )
    }

    fun parseFrame(data: ByteArray): ApprovalFrame? {
        if (data.size < 9 || data.size > ApprovalPolicy.maxFrame) return null
        val op = ApprovalOp.from(data[0].toInt() and 0xff) ?: return null
        val requestID = data.copyOfRange(1, 9)
        val body = data.copyOfRange(9, data.size)
        if (op == ApprovalOp.APPROVE && (body.isEmpty() || body.size > ApprovalPolicy.signatureMax)) return null
        if ((op == ApprovalOp.DECLINE || op == ApprovalOp.CANCEL) && body.isNotEmpty()) return null
        if (op == ApprovalOp.REQUEST && parseApprove(body) == null) return null
        if (op == ApprovalOp.ENROLL_BEGIN && parseEnroll(body) == null) return null
        return ApprovalFrame(op, requestID, body)
    }

    private fun field(type: Int, text: String): ByteArray? {
        val escaped = ApprovalEscape.escape(text.toByteArray(Charsets.UTF_8)) ?: return null
        if (escaped.size > 0xffff) return null
        return byteArrayOf(type.toByte()) + u16(escaped.size) + escaped
    }

    private fun u16(value: Int): ByteArray = byteArrayOf((value shr 8).toByte(), value.toByte())
    private fun u32(value: Long): ByteArray = byteArrayOf(
        (value shr 24).toByte(), (value shr 16).toByte(), (value shr 8).toByte(), value.toByte(),
    )
    private fun u64(value: Long): ByteArray {
        val out = ByteArray(8)
        for (shift in 0..7) out[shift] = (value ushr (56 - 8 * shift)).toByte()
        return out
    }
    private fun readU16(data: ByteArray, offset: Int): Int? {
        if (offset < 0 || offset + 2 > data.size) return null
        return ((data[offset].toInt() and 0xff) shl 8) or (data[offset + 1].toInt() and 0xff)
    }
    private fun readU32(data: ByteArray, offset: Int): Long? {
        val high = readU16(data, offset) ?: return null
        val low = readU16(data, offset + 2) ?: return null
        return ((high.toLong() shl 16) or low.toLong()) and 0xffffffffL
    }
    private fun readU64(data: ByteArray, offset: Int): Long? {
        val high = readU32(data, offset) ?: return null
        val low = readU32(data, offset + 4) ?: return null
        return (high shl 32) or low
    }
}

object ApprovalCompare {
    fun code(challenge: ByteArray, spki: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(challenge + spki)
        var value = 0
        for (byte in digest) value = (value * 256 + (byte.toInt() and 0xff)) % 1_000_000
        return "%06d".format(value)
    }
}

class ApprovalNonceMemory {
    private val seen = ArrayList<ByteArray>()
    fun accept(nonce: ByteArray): Boolean {
        if (nonce.size != 32) return false
        if (seen.any { it.contentEquals(nonce) }) return false
        seen.add(nonce.copyOf())
        if (seen.size > 64) repeat(seen.size - 64) { seen.removeAt(0) }
        return true
    }
}

object ApprovalPhone {
    fun maySign(issuedAt: Long, expiresAt: Long, now: Long, nonce: ByteArray, memory: ApprovalNonceMemory): Boolean {
        if (now > expiresAt + ApprovalPolicy.skewMs) return false
        if (issuedAt > now + ApprovalPolicy.skewMs) return false
        return memory.accept(nonce)
    }

    /** A missing window list, a locked Mac, or an ended session does not show the sheet. */
    fun mayPresent(paired: Boolean, ended: Boolean, hasList: Boolean, locked: Boolean?): Boolean =
        paired && !ended && hasList && locked != true
}

class ApprovalRateLimit {
    private val stamps = ArrayList<Long>()
    fun allow(now: Long): Boolean {
        stamps.removeAll { now < it || now - it >= 60_000 }
        if (stamps.size >= ApprovalPolicy.ratePerMinute) return false
        stamps.add(now)
        return true
    }
}

data class ApprovalRecord(
    val uid: Long,
    val macFingerprint: ByteArray,
    val devicePin: ByteArray,
    val approvalSPKI: ByteArray,
    val platform: String,
    val protection: String,
    val enrolledAt: Long,
    val displayName: String,
) {
    val paired: Boolean
        get() = (platform == "ios" && protection == "secureEnclave") || (platform == "android" && protection == "strongBox")

    fun xml(): String? {
        if (!paired || macFingerprint.size != 32 || devicePin.size != 32 || approvalSPKI.size != ApprovalPolicy.spkiLength) return null
        val name = xmlText(displayName) ?: return null
        val lines = listOf(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
            "<plist version=\"1.0\">",
            "<dict>",
            "<key>approvalSPKI</key>",
            "<data>${b64(approvalSPKI)}</data>",
            "<key>devicePin</key>",
            "<data>${b64(devicePin)}</data>",
            "<key>displayName</key>",
            "<string>$name</string>",
            "<key>enrolledAt</key>",
            "<integer>$enrolledAt</integer>",
            "<key>macFingerprint</key>",
            "<data>${b64(macFingerprint)}</data>",
            "<key>platform</key>",
            "<string>$platform</string>",
            "<key>protection</key>",
            "<string>$protection</string>",
            "<key>uid</key>",
            "<integer>$uid</integer>",
            "<key>version</key>",
            "<integer>1</integer>",
            "</dict>",
            "</plist>",
            "",
        )
        return lines.joinToString("\n")
    }

    companion object {
        fun parse(xml: String): ApprovalRecord? {
            val spki = data(xml, "approvalSPKI") ?: return null
            val pin = data(xml, "devicePin") ?: return null
            val name = text(xml, "displayName") ?: return null
            val enrolled = integer(xml, "enrolledAt") ?: return null
            val mac = data(xml, "macFingerprint") ?: return null
            val platform = text(xml, "platform") ?: return null
            val protection = text(xml, "protection") ?: return null
            val uid = integer(xml, "uid") ?: return null
            if (uid > UInt.MAX_VALUE.toLong() || integer(xml, "version") != 1L) return null
            val record = ApprovalRecord(uid, mac, pin, spki, platform, protection, enrolled, name)
            if (!record.paired || record.xml() != xml) return null
            return record
        }

        private fun xmlText(name: String): String? {
            val bytes = name.toByteArray(Charsets.UTF_8)
            if (name.isEmpty() || bytes.size > 64 || bytes.any { (it.toInt() and 0xff) < 0x20 || it.toInt() and 0xff == 0x7f }) return null
            return name.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        }

        private fun b64(data: ByteArray) = Base64.getEncoder().encodeToString(data)
        private fun data(xml: String, key: String): ByteArray? {
            val raw = element(xml, key, "data") ?: return null
            if (raw.contains('\n')) return null
            return try { Base64.getDecoder().decode(raw) } catch (_: IllegalArgumentException) { null }
        }
        private fun text(xml: String, key: String): String? {
            val raw = element(xml, key, "string") ?: return null
            val name = raw.replace("&gt;", ">").replace("&lt;", "<").replace("&amp;", "&")
            return if (xmlText(name) == raw) name else null
        }
        private fun integer(xml: String, key: String): Long? {
            val raw = element(xml, key, "integer") ?: return null
            val value = raw.toLongOrNull() ?: return null
            return if (value.toString() == raw) value else null
        }
        private fun element(xml: String, key: String, tag: String): String? {
            val needle = "<key>$key</key>\n<$tag>"
            val start = xml.indexOf(needle)
            if (start < 0) return null
            val from = start + needle.length
            val end = xml.indexOf("</$tag>", from)
            if (end < 0) return null
            return xml.substring(from, end)
        }
    }
}

object ApprovalLog {
    fun sanitizeDevice(name: String): String {
        val bytes = name.toByteArray(Charsets.UTF_8)
        if (bytes.isEmpty() || bytes.size > 32) return "-"
        val ok = bytes.all { byte ->
            val value = byte.toInt() and 0xff
            value in 'A'.code..'Z'.code || value in 'a'.code..'z'.code || value in '0'.code..'9'.code ||
                value == ' '.code || value == '.'.code || value == '_'.code || value == '-'.code
        }
        return if (ok) name else "-"
    }

    fun line(id: ByteArray, purpose: String, outcome: ApprovalOutcome, device: String, durationMs: Long): String? {
        if (id.size != 8 || (purpose != "sudo" && purpose != "enroll")) return null
        val hex = id.joinToString("") { "%02x".format(it) }
        return "approval id=$hex purpose=$purpose outcome=${outcome.name} device=${sanitizeDevice(device)} durationMs=$durationMs"
    }
}

object ApprovalCrypto {
    fun verify(spki: ByteArray, message: ByteArray, signature: ByteArray): Boolean {
        if (spki.size != ApprovalPolicy.spkiLength || !spki.copyOfRange(0, ApprovalPolicy.p256Prefix.size).contentEquals(ApprovalPolicy.p256Prefix)) return false
        if (signature.isEmpty() || signature.size > ApprovalPolicy.signatureMax) return false
        return try {
            val key = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(spki))
            val verifier = Signature.getInstance("SHA256withECDSA")
            verifier.initVerify(key)
            verifier.update(message)
            verifier.verify(signature)
        } catch (_: Exception) {
            false
        }
    }
}

data class ApprovalAuthorization(
    val securityLevel: Int,
    val fingerprintOnly: Boolean,
    val perUse: Boolean,
    val unlockedDeviceRequired: Boolean,
    val noAuthRequired: Boolean,
    val packageName: String?,
    val digest: ByteArray?,
)

enum class ChainTrust { trusted, rootAbsent, malformed, untrusted }

object ApprovalAttestation {
    const val packageName = "dev.appshare.android"
    const val debugPackageName = "dev.appshare.android.debug"
    val productionDigest: ByteArray? = null
    private var pinnedHardwareRoot: ByteArray? = null
    val googleHardwareRoot: ByteArray? get() = pinnedHardwareRoot

    fun acceptsPackage(name: String?) = name == packageName || name == debugPackageName

    /** Galaxy advertises approval only when a digest and a Google root are both pinned. */
    fun canAdvertise() = productionDigest != null && googleHardwareRoot != null

    fun androidMayEnroll(auth: ApprovalAuthorization, expectedDigest: ByteArray?): Boolean {
        if (expectedDigest == null || expectedDigest.size != 32 || auth.digest == null || !auth.digest.contentEquals(expectedDigest)) return false
        return auth.securityLevel == 2 && auth.fingerprintOnly && auth.perUse && auth.unlockedDeviceRequired &&
            !auth.noAuthRequired && acceptsPackage(auth.packageName)
    }

    fun chainTrusted(certificates: List<ByteArray>) = chainResult(certificates) == ChainTrust.trusted

    fun chainResult(certificates: List<ByteArray>): ChainTrust {
        if (certificates.isEmpty() || certificates.size > 8) return ChainTrust.malformed
        for (certificate in certificates) {
            if (certificate.isEmpty() || certificate.size > 8192 || certificate[0] != 0x30.toByte()) return ChainTrust.malformed
            val cursor = DerCursor(certificate)
            if (cursor.take(0x30) == null || !cursor.finished) return ChainTrust.malformed
        }
        val root = pinnedRoot() ?: return ChainTrust.rootAbsent
        return if (verifyChain(certificates, root)) ChainTrust.trusted else ChainTrust.untrusted
    }

    private fun pinnedRoot(): ByteArray? = googleHardwareRoot

    /** Verifies each certificate against the next, and the last against the pinned root. */
    private fun verifyChain(certificates: List<ByteArray>, root: ByteArray): Boolean {
        return try {
            val factory = CertificateFactory.getInstance("X.509")
            val certs = certificates.map { factory.generateCertificate(ByteArrayInputStream(it)) as X509Certificate }
            val anchor = factory.generateCertificate(ByteArrayInputStream(root)) as X509Certificate
            if (certs.isEmpty()) return false
            var previous = certs.first()
            for (index in 1 until certs.size) {
                previous.verify(certs[index].publicKey)
                previous = certs[index]
            }
            previous.verify(anchor.publicKey)
            true
        } catch (_: Exception) {
            false
        }
    }

    fun parseKeyDescription(der: ByteArray): ApprovalAuthorization? {
        val cursor = DerCursor(der)
        val body = cursor.take(0x30) ?: return null
        if (!cursor.finished) return null
        val fields = DerCursor(body)
        if (fields.integer() == null) return null
        val level = fields.enumerated() ?: return null
        if (fields.integer() == null || fields.enumerated() == null) return null
        if (fields.take(0x04) == null || fields.take(0x04) == null || fields.take(0x30) == null) return null
        val tee = fields.take(0x30) ?: return null
        if (!fields.finished) return null
        var auth = ApprovalAuthorization(level, false, true, false, false, null, null)
        val teeCursor = DerCursor(tee)
        while (!teeCursor.finished) {
            val item = teeCursor.explicit() ?: return null
            when (item.first) {
                503 -> auth = auth.copy(noAuthRequired = true)
                504 -> {
                    val inner = DerCursor(item.second)
                    val value = inner.integer() ?: return null
                    if (!inner.finished) return null
                    auth = auth.copy(fingerprintOnly = value == 2)
                }
                505 -> {
                    val inner = DerCursor(item.second)
                    val value = inner.integer() ?: return null
                    if (!inner.finished) return null
                    auth = auth.copy(perUse = value == 0)
                }
                509 -> auth = auth.copy(unlockedDeviceRequired = item.second.contentEquals(byteArrayOf(0x05, 0x00)))
                709 -> {
                    val inner = DerCursor(item.second)
                    val octets = inner.take(0x04) ?: return null
                    if (!inner.finished) return null
                    val parsed = packageInfo(octets) ?: return null
                    auth = auth.copy(packageName = parsed.first, digest = parsed.second)
                }
            }
        }
        return auth
    }

    private fun packageInfo(der: ByteArray): Pair<String, ByteArray>? {
        val root = DerCursor(der)
        val wrapped = root.take(0x30) ?: return null
        if (!root.finished) return null
        val wrappedCursor = DerCursor(wrapped)
        val set = wrappedCursor.take(0x31) ?: return null
        if (!wrappedCursor.finished) return null
        val setCursor = DerCursor(set)
        val info = setCursor.take(0x30) ?: return null
        if (!setCursor.finished) return null
        val infoCursor = DerCursor(info)
        val nameBytes = infoCursor.take(0x04) ?: return null
        val digests = infoCursor.take(0x31) ?: return null
        if (!infoCursor.finished) return null
        val digestCursor = DerCursor(digests)
        val digest = digestCursor.take(0x04) ?: return null
        if (!digestCursor.finished || digest.size != 32) return null
        return String(nameBytes, Charsets.UTF_8) to digest
    }
}

private class DerCursor(private val data: ByteArray) {
    private var index = 0
    val finished: Boolean get() = index == data.size

    fun take(tag: Int): ByteArray? {
        if (index >= data.size || (data[index].toInt() and 0xff) != tag) return null
        index += 1
        val count = readLength() ?: return null
        return slice(count)
    }

    fun integer(): Int? {
        val body = take(0x02) ?: return null
        if (body.size !in 1..4) return null
        return magnitude(body)
    }

    fun enumerated(): Int? {
        val body = take(0x0a) ?: return null
        if (body.size !in 1..4) return null
        return magnitude(body)
    }

    fun explicit(): Pair<Int, ByteArray>? {
        if (index >= data.size) return null
        val first = data[index].toInt() and 0xff
        if (first and 0xe0 != 0xa0) return null
        index += 1
        var number = first and 0x1f
        if (number == 0x1f) {
            number = 0
            var guardBits = 0
            while (true) {
                if (index >= data.size || guardBits >= 4) return null
                val byte = data[index].toInt() and 0xff
                index += 1
                number = (number shl 7) or (byte and 0x7f)
                guardBits += 1
                if (byte and 0x80 == 0) break
            }
        }
        val count = readLength() ?: return null
        val body = slice(count) ?: return null
        return number to body
    }

    private fun readLength(): Int? {
        if (index >= data.size) return null
        val byte = data[index].toInt() and 0xff
        index += 1
        if (byte < 0x80) return byte
        val octets = byte and 0x7f
        if (octets == 0 || octets > 2 || index + octets > data.size) return null
        var count = 0
        repeat(octets) {
            count = (count shl 8) or (data[index].toInt() and 0xff)
            index += 1
        }
        return count
    }

    private fun slice(count: Int): ByteArray? {
        if (count < 0 || index + count > data.size) return null
        val out = data.copyOfRange(index, index + count)
        index += count
        return out
    }

    private fun magnitude(body: ByteArray): Int? {
        if (body.size > 1 && body[0] == 0.toByte() && (body[1].toInt() and 0xff) < 0x80) return null
        var value = 0
        for (byte in body) {
            val unsigned = byte.toInt() and 0xff
            if (unsigned and 0x80 != 0 && value == 0 && body.size > 1 && body[0] != 0.toByte() && byte == body[0]) return null
            value = (value shl 8) or unsigned
        }
        return value
    }
}

private fun ArrayList<Byte>.addAll(bytes: ByteArray) { bytes.forEach { add(it) } }
private fun List<Byte>.toByteArray() = ByteArray(size) { this[it] }
