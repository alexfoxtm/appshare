package sill.protocol

object LanCompareCode {
    private const val LABEL = "appshare-pair-v1 compare"

    fun code(macProof: ByteArray): String {
        val d = Crypto.sha256(LABEL.toByteArray() + byteArrayOf(0) + macProof)
        var n = 0L
        for (i in 0 until 4) n = (n shl 8) or (d[i].toLong() and 0xFF)
        return (n % 1_000_000L).toString().padStart(6, '0')
    }
}
