package sill.android

import android.app.Activity
import android.graphics.Bitmap
import android.os.Bundle
import android.util.Log
import sill.protocol.AccountSnapshot
import java.io.File
import java.io.FileOutputStream

/**
 * Disposable chooser harness. It draws [ChooserScreen], the same
 * builder MainActivity uses, from [ChooserFixture] (inert callbacks).
 *
 * adb shell am start -n dev.appshare.android.debug/sill.android.ChooserCaptureActivity \
 *   --es state both --es output /sdcard/Android/data/dev.appshare.android.debug/files/chooser
 *
 * state: remote-timeout (default) | empty | paired | both | permission-setup | signed-in | authorizing | connecting.
 * Writes chooser-<state>-820.png and chooser-<state>-375.png, plus a large-text cover for remote-timeout.
 */
class ChooserCaptureActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val state = intent.getStringExtra("state") ?: "remote-timeout"
        val dir = outputDir()
        val models = LinkedHashMap<String, ChooserModel>()
        if (state == "remote-timeout") {
            models[state] = ChooserModel(
                caps = setOf("macs", "statusLine", "networkRunning", "networkAccount", "networkPeers"),
                status = "Mac Studio didn't answer.",
                networkStatus = DiscoveryStyle.Copy.CONNECTED,
                networkAccount = "studio@example.test · example.test",
                macs = listOf(ChooserEntry("Mac Studio", "Paired")),
                peers = listOf(ChooserEntry("MacBook Pro", "Check saved pairing")),
            )
        }
        if (state == ChooserFixture.STATE_EMPTY || state == ChooserFixture.STATE_BOTH) {
            models["empty"] = ChooserFixture.signedOutEmpty()
        }
        if (state == "permission-setup") {
            val empty = ChooserFixture.signedOutEmpty()
            models[state] = empty.copy(caps = empty.caps + "permissionSetup", onPermissions = {})
        }
        if (state == "signed-in" || state == "authorizing" || state == "connecting") {
            val authorizing = state == "authorizing"
            val account = AccountSnapshot(if (authorizing) "needsLogin" else "running",
                null, null, null, emptyList(), null, false)
            val face = ChooserContract.networkFace(account, authorizing, loginCancelled = false)
            val caps = when (state) {
                "authorizing" -> face.caps
                "connecting" -> face.caps + setOf("embeddedConnecting", "updateNotice")
                else -> face.caps + "networkPeersEmpty"
            }
            models[state] = ChooserModel(caps = caps, networkStatus = face.status)
        }
        if (state == ChooserFixture.STATE_PAIRED || state == ChooserFixture.STATE_BOTH || models.isEmpty()) {
            models["paired"] = ChooserFixture.onePairedSignedOut()
        }
        val written = ArrayList<String>()
        for ((name, model) in models) {
            for (page in intArrayOf(820, 375)) {
                written.add(writeCapture(dir, "chooser-$name-$page", ChooserScreen.renderPage(this, model, page)))
            }
            if (name == "remote-timeout") {
                val large = ChooserScreen.renderPage(this, model, 375, fontScale = 2f)
                written.add(writeCapture(dir, "chooser-$name-375-large-text", large))
            }
        }
        Log.i(TAG, "ready ${written.joinToString(" ")}")
        show(models.values.first())
    }

    private fun show(initial: ChooserModel) {
        val scaffold = DiscoveryScaffold(this)
        var columnWidthPx = 0
        var model = initial
        fun populate() {
            val density = resources.displayMetrics.density
            val fontScale = resources.configuration.fontScale
            val width = columnWidthPx.takeIf { it > 0 }
                ?: DiscoveryStyle.column(resources.displayMetrics.widthPixels, density).first
            ChooserScreen.populate(scaffold.column, scaffold.footer, model, width, density, fontScale,
                width / density < 480f || fontScale >= 1.3f)
        }
        model = model.copy(onToggleStyle = {
            model = model.copy(tiles = !model.tiles)
            populate()
        })
        scaffold.onConfigured = { populate() }
        scaffold.onPlaced = { placement ->
            if (columnWidthPx != placement.columnWidth) {
                columnWidthPx = placement.columnWidth
                populate()
            }
        }
        populate()
        setContentView(scaffold)
    }

    private fun writeCapture(dir: File, name: String, bitmap: Bitmap): String {
        val file = File(dir, "$name.png")
        FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
        Log.i(TAG, "wrote ${file.absolutePath}")
        return file.absolutePath
    }

    private fun outputDir(): File {
        val requested = intent.getStringExtra("output")?.let { File(it) }
        val fallback = getExternalFilesDir(null)?.let { File(it, "chooser") } ?: File(filesDir, "chooser")
        val dir = requested?.takeIf { it.mkdirs() || it.isDirectory } ?: fallback
        dir.mkdirs()
        return dir
    }

    companion object {
        const val TAG = "chooser-capture"
    }
}
