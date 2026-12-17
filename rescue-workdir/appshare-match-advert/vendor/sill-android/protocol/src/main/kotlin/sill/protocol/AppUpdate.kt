package sill.protocol

/** Update metadata travels only in response to a viewer request on kind 209. */
object AppUpdate {
    const val GENERATION = 1
    const val CHECK = 7
    const val INFO = 8
    const val DOWNLOAD = 9
    const val TIMEOUT_MS = 15_000L

    data class Artifact(val packageName: String, val versionName: String, val build: Long, val size: Long, val sha256: String) {
        fun matches(offer: FileTransfer.Offer): Boolean =
            offer.isValid && offer.size == size && offer.sha256 == sha256

        fun canInstall(packageName: String, installedBuild: Long, actualVersion: String?, actualBuild: Long,
                       installedSigners: Set<String>, archiveSigners: Set<String>): Boolean =
            this.packageName == packageName && build > installedBuild && actualBuild == build &&
                actualVersion == versionName && installedSigners.isNotEmpty() && installedSigners == archiveSigners
    }
    data class Info(val id: String, val artifact: Artifact?, val error: String?)

    fun check(id: String): ByteArray? = encode(CHECK, id, null)
    fun download(id: String, sha256: String): ByteArray? =
        if (FileTransfer.isValidSha256(sha256)) encode(DOWNLOAD, id, sha256) else null

    private fun encode(op: Int, id: String, sha: String?): ByteArray? {
        if (!FileTransfer.isValidToken(id)) return null
        val body = linkedMapOf<String, Any?>("id" to id)
        if (sha != null) body["sha256"] = sha
        return byteArrayOf(op.toByte()) + Json.bytes(body)
    }

    fun parseInfo(payload: ByteArray): Info? {
        if (payload.size !in 2..FileTransfer.MAX_CONTROL_PAYLOAD || payload[0].toInt() != INFO) return null
        val m = Json.parseObject(payload.copyOfRange(1, payload.size)) ?: return null
        val id = m.str("id")?.takeIf(FileTransfer::isValidToken) ?: return null
        val a = m.obj("artifact")
        val artifact = if (a == null) null else {
            val pkg = a.str("packageName")?.takeIf { it == "dev.appshare.android" || it == "dev.appshare.android.debug" } ?: return null
            val version = a.str("versionName")?.takeIf { it.isNotBlank() && it.length <= 64 } ?: return null
            val build = a.long("build")?.takeIf { it > 0 } ?: return null
            val size = a.long("size")?.takeIf { it in 1..FileTransfer.MAX_FILE_SIZE } ?: return null
            val sha = a.str("sha256")?.takeIf(FileTransfer::isValidSha256) ?: return null
            Artifact(pkg, version, build, size, sha)
        }
        val error = m.str("error")?.let { SafeText.label(it, 240) }
        return Info(id, artifact, error)
    }
}
