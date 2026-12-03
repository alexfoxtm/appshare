package sill.android

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.Bundle
import android.util.Log
import android.view.Gravity
import android.widget.FrameLayout
import androidx.window.layout.FoldingFeature
import java.io.File
import java.io.FileOutputStream
import sill.protocol.AccountSnapshot
import sill.protocol.AppUpdate
import sill.protocol.ClipboardWire
import sill.protocol.MicPanel
import sill.protocol.ScopedFrameRate
import sill.protocol.Source
import sill.protocol.WindowInfo
import sill.protocol.WindowList

/**
 * Disposable chooser harness. It draws [ChooserScreen], the same
 * builder MainActivity uses, from [ChooserFixture] (inert callbacks).
 *
 * adb shell am start -n dev.appshare.android.debug/sill.android.ChooserCaptureActivity \
 *   --es state both --es output /sdcard/Android/data/dev.appshare.android.debug/files/chooser
 *
 * state=session opens an inert StreamView; optional cover=true or posture=book/tabletop.
 * Chooser states: remote-timeout (default) | empty | paired | both | permission-setup | signed-in | authorizing | connecting.
 * Writes chooser-<state>-820.png and chooser-<state>-375.png, plus a large-text cover for remote-timeout.
 */
class ChooserCaptureActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val state = intent.getStringExtra("state") ?: "remote-timeout"
        if (state == "session") {
            showSession()
            return
        }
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

    /** Production session views with an invented window list and inert host callbacks. */
    private fun showSession() {
        val stream = StreamView(this, send = {}, onWindows = {}, onDisconnect = {},
            onMenus = {}, onPaste = {}, onClipboardOptions = {})
        val root = FrameLayout(this)
        setContentView(root)
        val width = if (intent.getBooleanExtra("cover", false)) GalaxyChrome.dp(this, 375)
            .coerceAtMost(resources.displayMetrics.widthPixels) else FrameLayout.LayoutParams.MATCH_PARENT
        root.addView(stream, FrameLayout.LayoutParams(width, FrameLayout.LayoutParams.MATCH_PARENT, Gravity.CENTER))
        val scope = "00000000-0000-4000-8000-000000000001"
        val frame = ScopedFrameRate(scope, false)
        val list = WindowList("Fixture Mac", listOf(WindowInfo(1, "Sample window", "Sample app",
            "example.test.sample", 1280, 800)), Source.Window(1), "fixture", null, null, null,
            ClipboardWire.GENERATION, microphone = 1, scopedWindow = true, scopedMic = scope,
            scopedWindowSwitch = scope, scopedFrameRate = frame, galaxyUpdate = AppUpdate.GENERATION)
        stream.onHostList(list, 1)
        stream.windowPickerOffered = true
        stream.frameRateOffer = { frame }
        stream.setRemoteMenusAvailable(true)
        stream.setAppAudio(VoiceUi(scope, listening = false, voice = false, muted = false))
        stream.placeAccessory(MicConsentRow(this, {}, {}).apply {
            render(MicPanel("Share Microphone", "Use this device’s microphone with the shared app.",
                consent = false, enabled = true), chooseApp = false)
        })
        stream.setVideoSize(1280, 800)
        val posture = intent.getStringExtra("posture")
        stream.post {
            if (posture != "book" && posture != "tabletop") {
                stream.onWindowFeature(null)
                return@post
            }
            val origin = IntArray(2)
            stream.getLocationInWindow(origin)
            val book = posture == "book"
            val crease = if (book) Rect(stream.width / 2 - 2, 0, stream.width / 2 + 2, stream.height)
                else Rect(0, stream.height / 2 - 2, stream.width, stream.height / 2 + 2)
            crease.offset(origin[0], origin[1])
            stream.onWindowFeature(object : FoldingFeature {
                override val bounds = crease
                override val isSeparating = true
                override val occlusionType = FoldingFeature.OcclusionType.FULL
                override val orientation = if (book) FoldingFeature.Orientation.VERTICAL else FoldingFeature.Orientation.HORIZONTAL
                override val state = FoldingFeature.State.HALF_OPENED
            })
        }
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
