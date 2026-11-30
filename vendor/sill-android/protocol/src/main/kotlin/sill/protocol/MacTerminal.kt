package sill.protocol

import java.nio.ByteBuffer
import java.util.UUID

/** AppShare's paired Mac terminal extension (kind 210). */
object MacTerminal {
    const val GENERATION = 1
    const val RESUME_GENERATION = 1
    const val PERSISTENCE_GENERATION = 1
    const val MAX_DATA = 4096
    private const val HEADER = 37
    const val MAX_PAYLOAD = HEADER + MAX_DATA

    data class Size(val columns: Int, val rows: Int) {
        init {
            require(columns in 2..360 && rows in 2..120)
        }
    }

    enum class EndReason { EXITED, UNAVAILABLE, BUSY, FAILURE, LOCKED, DISCONNECTED, PAUSED, MISSING }

    /** The saved shell stays the same while each connection gets a fresh attachment ID. */
    data class Attachment(val session: UUID, val reattach: Boolean)

    sealed interface Event {
        val id: UUID
        data class Opened(override val id: UUID) : Event
        data class Output(override val id: UUID, val bytes: ByteArray) : Event
        data class Ended(override val id: UUID, val reason: EndReason) : Event
    }

    fun offered(list: WindowList?) = list?.macTerminal == GENERATION &&
        list.locked != true && list.offConsole != true

    fun resumable(list: WindowList?) = offered(list) && list?.macTerminalResume == RESUME_GENERATION

    fun persistent(list: WindowList?) = resumable(list) && list?.macTerminalPersistence == PERSISTENCE_GENERATION

    fun open(id: UUID, size: Size) = dimensions(1, id, size)
    fun open(id: UUID, size: Size, attachment: Attachment): ByteArray =
        header(if (attachment.reattach) 10 else 9, id, 40)
            .putShort(size.columns.toShort()).putShort(size.rows.toShort())
            .put(attachment.session.toString().toByteArray(Charsets.US_ASCII)).array()
    fun resize(id: UUID, size: Size) = dimensions(5, id, size)
    fun input(id: UUID, bytes: ByteArray): ByteArray {
        require(bytes.size in 1..MAX_DATA)
        return header(3, id, bytes.size).put(bytes).array()
    }

    fun close(id: UUID) = header(6, id, 0).array()
    fun detach(id: UUID) = header(8, id, 0).array()

    fun readEvent(payload: ByteArray): Event? {
        if (payload.size !in HEADER..MAX_PAYLOAD) return null
        val op = payload[0].toInt()
        val bodyLength = payload.size - HEADER
        if (when (op) {
                2 -> bodyLength != 0
                4 -> bodyLength == 0
                7 -> bodyLength != 1 || payload[HEADER].toInt() !in EndReason.entries.indices
                else -> true
            }) return null
        val token = String(payload, 1, HEADER - 1, Charsets.US_ASCII)
        val id = try { UUID.fromString(token) } catch (_: IllegalArgumentException) { return null }
        if (id.toString() != token) return null
        return when (op) {
            2 -> Event.Opened(id)
            4 -> Event.Output(id, payload.copyOfRange(HEADER, payload.size))
            else -> Event.Ended(id, EndReason.entries[payload[HEADER].toInt()])
        }
    }

    private fun dimensions(op: Int, id: UUID, size: Size) =
        header(op, id, 4).putShort(size.columns.toShort()).putShort(size.rows.toShort()).array()

    private fun header(op: Int, id: UUID, bodyLength: Int) = ByteBuffer.allocate(HEADER + bodyLength)
        .put(op.toByte()).put(id.toString().toByteArray(Charsets.US_ASCII))
}
