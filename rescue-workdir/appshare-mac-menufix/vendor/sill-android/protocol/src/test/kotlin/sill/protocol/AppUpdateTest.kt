package sill.protocol

import kotlin.test.*

class AppUpdateTest {
    private val id = "b7d09c43-0412-45ca-8547-7f0a245d6c12"
    private val sha = "a".repeat(64)
    private fun info(packageName: String = "dev.appshare.android.debug", build: Long = 146L): ByteArray =
        byteArrayOf(AppUpdate.INFO.toByte()) + Json.bytes(mapOf(
            "id" to id,
            "artifact" to mapOf("packageName" to packageName, "versionName" to "0.6.2",
                "build" to build, "size" to 123L, "sha256" to sha)))

    @Test fun requestedMetadataMatchesVerifiedOwnPackageAndExactSigners() {
        assertEquals(AppUpdate.CHECK, AppUpdate.check(id)!!.first().toInt())
        val request = Json.parseObject(AppUpdate.download(id, sha)!!.drop(1).toByteArray())!!
        assertEquals(id, request.str("id"))
        assertEquals(sha, request.str("sha256"))
        val update = AppUpdate.parseInfo(info())!!
        assertEquals(id, update.id)
        val artifact = update.artifact!!
        val offer = FileTransfer.Offer(id, "AppShare.apk", 123, sha)
        assertTrue(artifact.matches(offer))
        assertTrue(artifact.canInstall("dev.appshare.android.debug", 145, "0.6.2", 146, setOf("trusted"), setOf("trusted")))
    }

    @Test fun malformedWrongPackageOldBuildOrWrongSignerCannotBeInstalled() {
        assertNull(AppUpdate.check("not-a-token"))
        assertNull(AppUpdate.parseInfo(byteArrayOf(8) + ByteArray(2048)))
        assertNull(AppUpdate.parseInfo(info("other.app")))
        val artifact = AppUpdate.parseInfo(info())!!.artifact!!
        assertFalse(artifact.matches(FileTransfer.Offer(id, "AppShare.apk", 122, sha)))
        assertFalse(artifact.canInstall("dev.appshare.android", 145, "0.6.2", 146, setOf("trusted"), setOf("trusted")))
        assertFalse(artifact.canInstall("dev.appshare.android.debug", 146, "0.6.2", 146, setOf("trusted"), setOf("trusted")))
        assertFalse(artifact.canInstall("dev.appshare.android.debug", 145, "0.6.1", 146, setOf("trusted"), setOf("trusted")))
        assertFalse(artifact.canInstall("dev.appshare.android.debug", 145, "0.6.2", 146, setOf("trusted"), setOf("foreign")))
        assertFalse(artifact.canInstall("dev.appshare.android.debug", 145, "0.6.2", 146, emptySet(), emptySet()))
    }
}
