package sill.protocol

import java.nio.ByteBuffer

/**
 * Explicit Mac → Galaxy single-file transfer over the authenticated AppShare session (kind 209).
 *
 * Wire format matches Sources/StreamProtocol/FileTransfer.swift byte for byte:
 * - op 1 (offer, host → device):    0x01 + UTF-8 JSON {id, name, size, sha256, mimeType?}
 * - op 2 (chunk, host → device):    0x02 + id(36 ASCII lowercase UUID) + offset(8 BE) + bytes(1..65536)
 * - op 3 (accept, device → host):   0x03 + UTF-8 JSON {id, window?}
 * - op 4 (ack, device → host):      0x04 + UTF-8 JSON {id, received}
 * - op 5 (complete, device → host): 0x05 + UTF-8 JSON {id, verified}
 * - op 6 (cancel, both ways):       0x06 + UTF-8 JSON {id, reason}
 */
object FileTransfer {
    const val GENERATION = 1
    const val CHUNK_SIZE = 65_536
    /** Maximum single-file size accepted per transfer: 100 MiB. */
    const val MAX_FILE_SIZE = 100L * 1024L * 1024L
    /** Maximum in-flight window requested by receiver (4 × 64 KiB = 256 KiB). */
    const val MAX_WINDOW_BYTES = 4L * CHUNK_SIZE
    const val MAX_CONTROL_PAYLOAD = 2_048
    const val MAX_DEVICE_PAYLOAD = 2_048
    const val TOKEN_LENGTH = 36
    const val CHUNK_HEADER_BYTES = 1 + TOKEN_LENGTH + 8
    const val MAX_HOST_PAYLOAD = CHUNK_HEADER_BYTES + CHUNK_SIZE
    const val MAX_FILENAME_BYTES = 255
    const val MAX_MIME_TYPE_BYTES = 128
    const val OFFER_TIMEOUT_MS = 60_000L
    const val TRANSFER_IDLE_TIMEOUT_MS = 30_000L
    const val EMPTY_SHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    const val OP_OFFER = 1
    const val OP_CHUNK = 2
    const val OP_ACCEPT = 3
    const val OP_ACK = 4
    const val OP_COMPLETE = 5
    const val OP_CANCEL = 6

    const val REASON_DECLINED = "declined"
    const val REASON_CANCELLED = "cancelled"
    const val REASON_BUSY = "busy"
    const val REASON_BACKGROUND = "background"
    const val REASON_LOCKED = "locked"
    const val REASON_HASH_MISMATCH = "hashMismatch"
    const val REASON_INVALID = "invalid"
    const val REASON_STORAGE = "storage"
    const val REASON_FAILED = "failed"
    const val REASON_TIMEOUT = "timeout"
    const val REASON_DISCONNECTED = "disconnected"

    data class Offer(
        val id: String,
        val name: String,
        val size: Long,
        val sha256: String,
        val mimeType: String? = null,
    ) {
        val isValid: Boolean
            get() = isValidToken(id) &&
                isValidFileName(name) &&
                size in 0L..MAX_FILE_SIZE &&
                isValidSha256(sha256) &&
                (mimeType == null || sanitizeMimeType(mimeType) == mimeType)
    }

    data class Chunk(
        val id: String,
        val offset: Long,
        val data: ByteArray,
    ) {
        val isValid: Boolean
            get() = isValidToken(id) &&
                data.size in 1..CHUNK_SIZE &&
                offset in 0L..MAX_FILE_SIZE &&
                data.size.toLong() <= MAX_FILE_SIZE - offset

        override fun equals(other: Any?): Boolean =
            other is Chunk && id == other.id && offset == other.offset && data.contentEquals(other.data)

        override fun hashCode(): Int = (id.hashCode() * 31 + offset.hashCode()) * 31 + data.contentHashCode()
    }

    data class Accept(val id: String, val window: Long? = null) {
        val isValid: Boolean
            get() = isValidToken(id) && (window == null || window in 1L..(MAX_WINDOW_BYTES * 4L))
    }

    data class Ack(val id: String, val received: Long) {
        val isValid: Boolean
            get() = isValidToken(id) && received in 0L..MAX_FILE_SIZE
    }

    data class Complete(val id: String, val verified: Boolean) {
        val isValid: Boolean get() = isValidToken(id)
    }

    data class Cancel(val id: String, val reason: String) {
        val isValid: Boolean
            get() = isValidToken(id) && reason.isNotEmpty() && reason.toByteArray(Charsets.UTF_8).size <= 64 &&
                reason.all { it.code in 0x21..0x7E }
    }

    sealed class Message {
        data class OfferMsg(val offer: Offer) : Message()
        data class ChunkMsg(val chunk: Chunk) : Message()
        data class AcceptMsg(val accept: Accept) : Message()
        data class AckMsg(val ack: Ack) : Message()
        data class CompleteMsg(val complete: Complete) : Message()
        data class CancelMsg(val cancel: Cancel) : Message()
    }

    fun encode(message: Message): ByteArray? = when (message) {
        is Message.OfferMsg -> {
            if (!message.offer.isValid) null else encodeControl(OP_OFFER, linkedMapOf<String, Any?>(
                "id" to message.offer.id,
                "name" to message.offer.name,
                "size" to message.offer.size,
                "sha256" to message.offer.sha256,
            ).apply {
                if (message.offer.mimeType != null) put("mimeType", message.offer.mimeType)
            })
        }
        is Message.ChunkMsg -> {
            val c = message.chunk
            if (!c.isValid) null else {
                val out = ByteBuffer.allocate(CHUNK_HEADER_BYTES + c.data.size)
                out.put(OP_CHUNK.toByte())
                out.put(c.id.toByteArray(Charsets.US_ASCII))
                out.putLong(c.offset)
                out.put(c.data)
                out.array()
            }
        }
        is Message.AcceptMsg -> {
            val a = message.accept
            if (!a.isValid) null else encodeControl(OP_ACCEPT, linkedMapOf<String, Any?>("id" to a.id).apply {
                if (a.window != null) put("window", a.window)
            })
        }
        is Message.AckMsg -> {
            val a = message.ack
            if (!a.isValid) null else encodeControl(OP_ACK, linkedMapOf("id" to a.id, "received" to a.received))
        }
        is Message.CompleteMsg -> {
            val c = message.complete
            if (!c.isValid) null else encodeControl(OP_COMPLETE, linkedMapOf("id" to c.id, "verified" to c.verified))
        }
        is Message.CancelMsg -> {
            val c = message.cancel
            if (!c.isValid) null else encodeControl(OP_CANCEL, linkedMapOf("id" to c.id, "reason" to c.reason))
        }
    }

    private fun encodeControl(op: Int, fields: Map<String, Any?>): ByteArray? {
        val json = Json.bytes(fields)
        if (json.isEmpty() || 1 + json.size > MAX_CONTROL_PAYLOAD) return null
        return ByteArray(1 + json.size).also {
            it[0] = op.toByte()
            json.copyInto(it, 1)
        }
    }

    fun parse(payload: ByteArray): Message? {
        if (payload.isEmpty()) return null
        return when (payload[0].toInt() and 0xFF) {
            OP_OFFER -> {
                if (payload.size > MAX_CONTROL_PAYLOAD) return null
                val m = Json.parseObject(payload.copyOfRange(1, payload.size)) ?: return null
                val id = m.str("id") ?: return null
                val name = m.str("name") ?: return null
                val size = m.long("size") ?: return null
                val sha256 = m.str("sha256") ?: return null
                val rawMime = m.str("mimeType")
                if (m.containsKey("mimeType") && m["mimeType"] != null && rawMime == null) return null
                val offer = Offer(id, name, size, sha256, rawMime)
                if (offer.isValid) Message.OfferMsg(offer) else null
            }
            OP_CHUNK -> {
                if (payload.size <= CHUNK_HEADER_BYTES || payload.size > MAX_HOST_PAYLOAD) return null
                val id = String(payload, 1, TOKEN_LENGTH, Charsets.US_ASCII)
                if (!isValidToken(id)) return null
                val offset = ByteBuffer.wrap(payload, 1 + TOKEN_LENGTH, 8).long
                if (offset < 0L) return null
                val data = payload.copyOfRange(CHUNK_HEADER_BYTES, payload.size)
                val chunk = Chunk(id, offset, data)
                if (chunk.isValid) Message.ChunkMsg(chunk) else null
            }
            OP_ACCEPT -> {
                if (payload.size > MAX_CONTROL_PAYLOAD) return null
                val m = Json.parseObject(payload.copyOfRange(1, payload.size)) ?: return null
                val id = m.str("id") ?: return null
                val accept = Accept(id, m.long("window"))
                if (accept.isValid) Message.AcceptMsg(accept) else null
            }
            OP_ACK -> {
                if (payload.size > MAX_CONTROL_PAYLOAD) return null
                val m = Json.parseObject(payload.copyOfRange(1, payload.size)) ?: return null
                val id = m.str("id") ?: return null
                val received = m.long("received") ?: return null
                val ack = Ack(id, received)
                if (ack.isValid) Message.AckMsg(ack) else null
            }
            OP_COMPLETE -> {
                if (payload.size > MAX_CONTROL_PAYLOAD) return null
                val m = Json.parseObject(payload.copyOfRange(1, payload.size)) ?: return null
                val id = m.str("id") ?: return null
                val verified = m.bool("verified") ?: return null
                val complete = Complete(id, verified)
                if (complete.isValid) Message.CompleteMsg(complete) else null
            }
            OP_CANCEL -> {
                if (payload.size > MAX_CONTROL_PAYLOAD) return null
                val m = Json.parseObject(payload.copyOfRange(1, payload.size)) ?: return null
                val id = m.str("id") ?: return null
                val reason = m.str("reason") ?: return null
                val cancel = Cancel(id, reason)
                if (cancel.isValid) Message.CancelMsg(cancel) else null
            }
            else -> null
        }
    }

    fun isValidToken(value: String): Boolean = ScopedField.validToken(value)

    fun isValidSha256(value: String): Boolean =
        value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }

    /** Strict single-component file name: no path separators, relative segments, NUL, controls, or bidi overrides. */
    fun isValidFileName(value: String): Boolean {
        if (value == "." || value == ".." || value.isBlank()) return false
        if (value.toByteArray(Charsets.UTF_8).size > MAX_FILENAME_BYTES) return false
        var i = 0
        while (i < value.length) {
            val cp = Character.codePointAt(value, i)
            i += Character.charCount(cp)
            if (cp == '/'.code || cp == '\\'.code) return false
            if (cp < 0x20 || cp == 0x7F || cp in 0x80..0x9F) return false
            if (cp in 0x2028..0x202E || cp in 0x2066..0x2069) return false
            if (cp in 0x200B..0x200F || cp in 0x2060..0x2064 || cp == 0xFEFF) return false
        }
        return true
    }

    fun sanitizeMimeType(raw: String?): String? {
        val trimmed = raw?.trim()?.lowercase() ?: return null
        if (trimmed.isEmpty() || trimmed.length > MAX_MIME_TYPE_BYTES) return null
        val slash = trimmed.indexOf('/')
        if (slash <= 0 || slash != trimmed.lastIndexOf('/') || slash == trimmed.lastIndex) return null
        val type = trimmed.substring(0, slash)
        val subtype = trimmed.substring(slash + 1)
        fun validPart(s: String) = s.isNotEmpty() && s.all {
            it in '0'..'9' || it in 'a'..'z' || it == '.' || it == '-' || it == '+' || it == '_'
        }
        return if (validPart(type) && validPart(subtype)) trimmed else null
    }
}

/**
 * Pure receiver-side state machine for one Mac → Galaxy file transfer.
 *
 * Enforces explicit acceptance, single active transfer, exact transfer ID and sequential offset
 * validation, SHA-256 verification before user save, background/lock/revoke/disconnect cleanup,
 * and preserving an already-verified file only while the system save picker is open.
 */
class FileReceiveSession {
    sealed class Phase {
        object Idle : Phase()
        data class Offered(val offer: FileTransfer.Offer, val offeredAtMs: Long) : Phase()
        data class Receiving(
            val offer: FileTransfer.Offer,
            val receivedBytes: Long,
            val lastActivityAtMs: Long,
            val expectedOffset: Long = receivedBytes,
        ) : Phase()
        data class Verified(val offer: FileTransfer.Offer) : Phase()
        data class Saving(val offer: FileTransfer.Offer) : Phase()
    }

    data class Effect(
        val outgoing: List<FileTransfer.Message> = emptyList(),
        val deleteStaging: Boolean = false,
        val stageChunk: FileTransfer.Chunk? = null,
    )

    var phase: Phase = Phase.Idle
        private set

    fun onOffer(
        offer: FileTransfer.Offer,
        paired: Boolean,
        foreground: Boolean,
        locked: Boolean,
        nowMs: Long,
    ): Effect {
        if (!paired || !offer.isValid) return Effect()
        if (!foreground || locked) {
            return Effect(outgoing = listOf(FileTransfer.Message.CancelMsg(
                FileTransfer.Cancel(offer.id, if (locked) FileTransfer.REASON_LOCKED else FileTransfer.REASON_BACKGROUND),
            )))
        }
        if (phase != Phase.Idle) {
            return Effect(outgoing = listOf(FileTransfer.Message.CancelMsg(
                FileTransfer.Cancel(offer.id, FileTransfer.REASON_BUSY),
            )))
        }
        phase = Phase.Offered(offer, nowMs)
        return Effect()
    }

    fun accept(id: String, nowMs: Long): Effect {
        val current = phase as? Phase.Offered ?: return Effect()
        if (current.offer.id != id) return Effect()
        val acceptMsg = FileTransfer.Message.AcceptMsg(FileTransfer.Accept(id, FileTransfer.MAX_WINDOW_BYTES))
        if (current.offer.size == 0L) {
            return if (current.offer.sha256 == FileTransfer.EMPTY_SHA256) {
                phase = Phase.Verified(current.offer)
                Effect(outgoing = listOf(
                    acceptMsg,
                    FileTransfer.Message.AckMsg(FileTransfer.Ack(id, 0L)),
                    FileTransfer.Message.CompleteMsg(FileTransfer.Complete(id, verified = true)),
                ))
            } else {
                phase = Phase.Idle
                Effect(
                    outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(id, FileTransfer.REASON_HASH_MISMATCH))),
                    deleteStaging = true,
                )
            }
        }
        phase = Phase.Receiving(current.offer, receivedBytes = 0L, lastActivityAtMs = nowMs)
        return Effect(outgoing = listOf(acceptMsg))
    }

    fun decline(id: String): Effect {
        val current = phase as? Phase.Offered ?: return Effect()
        if (current.offer.id != id) return Effect()
        phase = Phase.Idle
        return Effect(outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(id, FileTransfer.REASON_DECLINED))))
    }

    fun cancelActive(reason: String = FileTransfer.REASON_CANCELLED): Effect = when (val current = phase) {
        is Phase.Offered -> {
            phase = Phase.Idle
            Effect(outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(current.offer.id, reason))))
        }
        is Phase.Receiving -> {
            phase = Phase.Idle
            Effect(
                outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(current.offer.id, reason))),
                deleteStaging = true,
            )
        }
        is Phase.Verified, is Phase.Saving -> {
            phase = Phase.Idle
            Effect(deleteStaging = true)
        }
        Phase.Idle -> Effect()
    }

    /** Validates exact transfer ID, sequential offset, size bounds, and in-flight window before staging bytes. */
    fun onChunk(chunk: FileTransfer.Chunk, nowMs: Long): Effect {
        val current = phase as? Phase.Receiving ?: return Effect()
        if (chunk.id != current.offer.id) return Effect()
        val length = chunk.data.size.toLong()
        val nextExpected = current.expectedOffset + length
        if (!chunk.isValid || chunk.offset != current.expectedOffset ||
            length > current.offer.size - current.expectedOffset ||
            nextExpected - current.receivedBytes > FileTransfer.MAX_WINDOW_BYTES
        ) {
            phase = Phase.Idle
            return Effect(
                outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(current.offer.id, FileTransfer.REASON_INVALID))),
                deleteStaging = true,
            )
        }
        phase = current.copy(expectedOffset = nextExpected, lastActivityAtMs = nowMs)
        return Effect(stageChunk = chunk)
    }

    /** Called after the chunk was written to private staging and hashed; verifies SHA-256 at EOF. */
    fun noteChunkStaged(id: String, newReceivedBytes: Long, finalSha256: String?, nowMs: Long): Effect {
        val current = phase as? Phase.Receiving ?: return Effect()
        if (current.offer.id != id) return Effect()
        if (newReceivedBytes !in current.receivedBytes..current.expectedOffset ||
            newReceivedBytes > current.offer.size
        ) {
            phase = Phase.Idle
            return Effect(
                outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(id, FileTransfer.REASON_INVALID))),
                deleteStaging = true,
            )
        }
        val ack = FileTransfer.Message.AckMsg(FileTransfer.Ack(id, newReceivedBytes))
        if (newReceivedBytes < current.offer.size) {
            phase = current.copy(receivedBytes = newReceivedBytes, lastActivityAtMs = nowMs)
            return Effect(outgoing = listOf(ack))
        }
        if (finalSha256 == null || !constantTimeEquals(finalSha256, current.offer.sha256)) {
            phase = Phase.Idle
            return Effect(
                outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(id, FileTransfer.REASON_HASH_MISMATCH))),
                deleteStaging = true,
            )
        }
        phase = Phase.Verified(current.offer)
        return Effect(outgoing = listOf(ack, FileTransfer.Message.CompleteMsg(FileTransfer.Complete(id, verified = true))))
    }

    fun onStorageError(id: String): Effect {
        val current = phase as? Phase.Receiving ?: return Effect()
        if (current.offer.id != id) return Effect()
        phase = Phase.Idle
        return Effect(
            outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(id, FileTransfer.REASON_STORAGE))),
            deleteStaging = true,
        )
    }

    fun onRemoteCancel(cancel: FileTransfer.Cancel): Effect = when (val current = phase) {
        is Phase.Offered -> if (current.offer.id == cancel.id) {
            phase = Phase.Idle
            Effect()
        } else Effect()
        is Phase.Receiving -> if (current.offer.id == cancel.id) {
            phase = Phase.Idle
            Effect(deleteStaging = true)
        } else Effect()
        else -> Effect()
    }

    fun beginSaving(id: String): Boolean {
        val current = phase as? Phase.Verified ?: return false
        if (current.offer.id != id) return false
        phase = Phase.Saving(current.offer)
        return true
    }

    /** Returns Saving → Verified when the user cancels the save picker without deleting staging. */
    fun cancelSaving(id: String): Boolean {
        val current = phase as? Phase.Saving ?: return false
        if (current.offer.id != id) return false
        phase = Phase.Verified(current.offer)
        return true
    }

    /**
     * Returns Saving → Verified after the destination refused the copy or the copy failed.
     * The verified file is kept so Save… can open the picker again without a retransfer.
     */
    fun failSaving(id: String): Boolean {
        val current = phase as? Phase.Saving ?: return false
        if (current.offer.id != id) return false
        phase = Phase.Verified(current.offer)
        return true
    }

    fun finishSaving(id: String): Effect {
        val current = phase as? Phase.Saving ?: return Effect()
        if (current.offer.id != id) return Effect()
        phase = Phase.Idle
        return Effect(deleteStaging = true)
    }

    /** Background/lock cancels offered or in-flight transfers, but preserves a verified file while the system save picker is open. */
    fun onBackground(): Effect = when (val current = phase) {
        is Phase.Offered -> {
            phase = Phase.Idle
            Effect(outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(current.offer.id, FileTransfer.REASON_BACKGROUND))))
        }
        is Phase.Receiving -> {
            phase = Phase.Idle
            Effect(
                outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(current.offer.id, FileTransfer.REASON_BACKGROUND))),
                deleteStaging = true,
            )
        }
        is Phase.Verified, is Phase.Saving, Phase.Idle -> Effect()
    }

    /** Mac locked or disconnected: ends offered/receiving transfers; keeps already-verified file only if save picker is open. */
    fun onDisconnect(revoked: Boolean): Effect {
        if (revoked) {
            val hadStaging = phase is Phase.Receiving || phase is Phase.Verified || phase is Phase.Saving
            phase = Phase.Idle
            return Effect(deleteStaging = hadStaging)
        }
        return when (phase) {
            is Phase.Offered -> {
                phase = Phase.Idle
                Effect()
            }
            is Phase.Receiving -> {
                phase = Phase.Idle
                Effect(deleteStaging = true)
            }
            is Phase.Verified, is Phase.Saving, Phase.Idle -> Effect()
        }
    }

    fun checkTimeout(nowMs: Long): Effect = when (val current = phase) {
        is Phase.Offered -> if (nowMs - current.offeredAtMs >= FileTransfer.OFFER_TIMEOUT_MS) {
            phase = Phase.Idle
            Effect(outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(current.offer.id, FileTransfer.REASON_TIMEOUT))))
        } else Effect()
        is Phase.Receiving -> if (nowMs - current.lastActivityAtMs >= FileTransfer.TRANSFER_IDLE_TIMEOUT_MS) {
            phase = Phase.Idle
            Effect(
                outgoing = listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(current.offer.id, FileTransfer.REASON_TIMEOUT))),
                deleteStaging = true,
            )
        } else Effect()
        else -> Effect()
    }

    private fun constantTimeEquals(a: String, b: String): Boolean {
        if (a.length != b.length) return false
        var diff = 0
        for (i in a.indices) diff = diff or (a[i].code xor b[i].code)
        return diff == 0
    }
}
