package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.SystemClock
import android.provider.Settings
import android.text.format.Formatter
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import android.content.res.ColorStateList
import sill.protocol.AppUpdate
import sill.protocol.DesignTokens
import sill.protocol.FileTransfer
import sill.protocol.Session
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

/** An update is requested on the existing paired session and installed only after a second tap. */
internal class GalaxyUpdate(
    private val activity: Activity,
    private val main: Handler,
    private val current: () -> Session?,
    private val ready: () -> Boolean,
    private val tell: (String) -> Unit,
    private val discard: (String) -> Unit,
    private val receiving: (String) -> Boolean,
    private val dialogPane: () -> android.graphics.Rect?,
    private val onProgressChanged: () -> Unit,
) {
    private data class Request(
        val owner: Session,
        val id: String,
        val expires: Long,
        val artifact: AppUpdate.Artifact?,
        val downloading: Boolean = false,
        val downloadStartedAt: Long? = null,
    )
    @Volatile private var request: Request? = null
    private val retiredDownloads = LinkedHashSet<String>()
    private var dialog: AlertDialog? = null
    var progressBanner: GalaxyTransferBanner? = null
        private set
    @Volatile private var verified: Pair<Request, File>? = null
    private var awaitingPermission = false
    private var preparingInstall = false
    private var acceptedAt: Long? = null
    private var installOfferedAt: Long? = null
    private var foreground = false
    private val presentConsent: (Intent) -> Boolean = { intent ->
        if (!foreground || activity.isFinishing || activity.isDestroyed) false
        else try { activity.startActivity(intent); true } catch (_: Exception) { false }
    }
    private var acceptedId: String? = null
    @Volatile private var closed = false
    private val io = Executors.newSingleThreadExecutor { r -> Thread(r, "appshare-update").apply { isDaemon = true } }
    private val timeout = Runnable {
        if (request != null && verified == null) {
            retire()
            tell("The Mac didn’t answer the update request. Check that both apps support updates.")
        }
    }

    // A cancelled download's offer may already be on the wire.
    fun owns(id: String): Boolean = request?.id == id || id in retiredDownloads

    fun downloadVersion(id: String): String? {
        val r = request ?: return null
        if (acceptedId != id || r.id != id) return null
        val artifact = r.artifact ?: return null
        return "Version ${artifact.versionName} (${artifact.build})"
    }

    fun check() {
        if (UpdateInstallReceiver.installing) {
            UpdateInstallReceiver.attach(activity, presentConsent)
            tell("Finish the Android update confirmation first.")
            return
        }
        if (awaitingPermission || preparingInstall) return
        if (!ready()) { tell("Connect to your paired Mac to check for updates."); return }
        val owner = current() ?: return
        if (!offered(owner)) { tell("This Mac does not offer Galaxy updates."); return }
        val pending = request
        if (pending?.owner === owner && pending.downloading &&
            (acceptedId == null || receiving(pending.id) || verified?.first === pending)) return
        retire()
        val r = Request(owner, UUID.randomUUID().toString(), SystemClock.uptimeMillis() + AppUpdate.TIMEOUT_MS, null)
        request = r
        val payload = AppUpdate.check(r.id) ?: return
        if (!owner.sendFileTransfer(payload) { request === r && current() === owner && offered(owner) && ready() }) {
            clear()
            tell("The Mac is no longer connected.")
            return
        }
        dialog = AlertDialog.Builder(activity).setTitle("Update from your Mac")
            .setMessage("Checking for an AppShare update…")
            .setNegativeButton("Cancel") { _, _ -> cancel(r) }.setOnCancelListener { cancel(r) }.showSheet()
        main.postDelayed(timeout, AppUpdate.TIMEOUT_MS)
    }

    fun onWire(owner: Session, payload: ByteArray): Boolean {
        if (payload.firstOrNull()?.toInt() != AppUpdate.INFO) return false
        val info = AppUpdate.parseInfo(payload) ?: return true
        val r = request ?: return true
        if (acceptedId == r.id || r.owner !== owner || current() !== owner || info.id != r.id || !ready() || SystemClock.uptimeMillis() > r.expires) return true
        main.removeCallbacks(timeout)
        dialog?.dismiss()
        if (r.downloading) {
            retire()
            tell(info.error ?: "The Mac could not start the download. Check for an update again.")
            return true
        }
        if (r.artifact != null) return true
        val artifact = info.artifact
        val installed = ownPackage()
        if (artifact == null || artifact.packageName != activity.packageName || artifact.build <= installed.longVersionCode) {
            clear()
            tell(info.error ?: if (artifact != null && artifact.packageName != activity.packageName)
                "The Mac has an update for a different AppShare package." else "No newer AppShare build is available on this Mac.")
            return true
        }
        request = r.copy(artifact = artifact)
        val shown = request!!
        dialog = AlertDialog.Builder(activity).setCustomTitle(updateTitle("AppShare ${artifact.versionName} (${artifact.build})"))
            .setMessage("${Formatter.formatShortFileSize(activity, artifact.size)} from your paired Mac.")
            .setPositiveButton("Download") { _, _ -> download(shown) }
            .setNegativeButton("Cancel") { _, _ -> cancel(shown) }.setOnCancelListener { cancel(shown) }.showSheet()
            .withPrimary()
        return true
    }

    private fun download(shown: Request) {
        if (request !== shown) return
        if (current() !== shown.owner || !offered(shown.owner) || !ready()) { retire(); return }
        val artifact = shown.artifact ?: return
        val r = Request(
            shown.owner, UUID.randomUUID().toString(), SystemClock.uptimeMillis() + AppUpdate.TIMEOUT_MS,
            artifact, downloading = true, downloadStartedAt = SystemClock.elapsedRealtime(),
        )
        request = r
        val payload = AppUpdate.download(r.id, artifact.sha256) ?: return
        if (!r.owner.sendFileTransfer(payload) { request === r && current() === r.owner && offered(r.owner) && ready() }) {
            clear()
            tell("The Mac is no longer connected.")
            return
        }
        showProgress(r, "Downloading AppShare update", "Waiting for your Mac", "Cancel")
        main.postDelayed(timeout, AppUpdate.TIMEOUT_MS)
    }

    /** Only the exact requested update bypasses the generic incoming-file consent prompt. */
    fun accepts(owner: Session, offer: FileTransfer.Offer): Boolean {
        val r = request ?: return false
        if (!r.downloading || acceptedId != null || r.id != offer.id || r.owner !== owner) return false
        if (current() !== owner || !ready() || owner.windowList?.locked == true || owner.windowList?.offConsole == true ||
            SystemClock.uptimeMillis() > r.expires || r.artifact?.matches(offer) != true) {
            clear()
            return false
        }
        main.removeCallbacks(timeout)
        acceptedId = r.id
        dismissProgress()
        val now = SystemClock.elapsedRealtime()
        acceptedAt = now
        r.downloadStartedAt?.let { started ->
            Log.i("AppShareUpdate", "download_offer_received elapsed_ms=${now - started}")
        }
        return true
    }

    fun received(owner: Session, offer: FileTransfer.Offer, file: File): Boolean {
        val r = request ?: return false
        if (!r.downloading || acceptedId != r.id || r.owner !== owner || r.id != offer.id) return false
        if (current() !== owner || !ready() || r.artifact?.matches(offer) != true) {
            retire()
            return true
        }
        r.downloadStartedAt?.let { started ->
            val now = SystemClock.elapsedRealtime()
            val transfer = acceptedAt?.let { " transfer_ms=${now - it}" }.orEmpty()
            Log.i("AppShareUpdate", "download_complete elapsed_ms=${now - started}$transfer bytes=${offer.size}")
        }
        verified = r to file
        showProgress(r, "Verifying AppShare update", "Checking signature", "Discard")
        io.execute {
            val started = SystemClock.elapsedRealtime()
            val valid = validArchive(r, file)
            val verificationMs = SystemClock.elapsedRealtime() - started
            main.post {
                if (closed || verified?.first !== r) return@post
                if (!valid || current() !== owner || !ready()) {
                    retire()
                    tell("This file is not a newer, correctly signed AppShare update.")
                } else {
                    Log.i("AppShareUpdate", "verification_complete elapsed_ms=$verificationMs")
                    installOfferedAt = SystemClock.elapsedRealtime()
                    dismissProgress()
                    showInstall(r, file)
                }
            }
        }
        return true
    }

    private fun showProgress(r: Request, title: String, status: String, cancelLabel: String) {
        val artifact = r.artifact ?: return
        progressBanner = GalaxyTransferBanner(
            activity, title, "Version ${artifact.versionName} (${artifact.build})", status,
            cancelLabel, "$cancelLabel AppShare update",
        ) { cancel(r) }.also(::determinateProgressRole)
        onProgressChanged()
    }

    private fun dismissProgress() {
        if (progressBanner == null) return
        progressBanner = null
        onProgressChanged()
    }

    private fun AlertDialog.Builder.showSheet(): AlertDialog =
        GalaxyChrome.show(create(), sheet = true, anchor = activity.window.decorView, workspace = dialogPane)

    /** The update sheet's one primary: action.primary fill, text.onAction label. */
    private fun AlertDialog.withPrimary(): AlertDialog = apply {
        getButton(AlertDialog.BUTTON_POSITIVE)?.let { GalaxyStyles.button(it, ButtonHierarchy.PRIMARY) }
        getButton(AlertDialog.BUTTON_NEGATIVE)?.let { GalaxyStyles.button(it, ButtonHierarchy.TERTIARY) }
    }

    /** The sheet title with the brand "Update" badge beside it. */
    private fun updateTitle(title: String): View = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val gutter = GalaxyStyles.dp(activity, DesignTokens.Layout.GUTTER_DP)
        setPaddingRelative(gutter, GalaxyStyles.dp(activity, DesignTokens.Space.LG_DP), gutter, 0)
        addView(TextView(activity).apply {
            text = title
            GalaxyType.TITLE.style(this)
            setTextColor(DesignTokens.Text.PRIMARY)
            isAccessibilityHeading = true
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        addView(GalaxyStyles.badge(activity, UPDATE_BADGE, AppShareTone.BRAND),
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                marginStart = GalaxyStyles.dp(activity, DesignTokens.Space.SM_DP)
            })
    }

    /** C13 determinate: track bg.control, fill fg.brand. The banner's bar turns determinate on its first byte count. */
    private fun determinateProgressRole(banner: View) {
        if (banner is ProgressBar) {
            banner.progressTintList = ColorStateList.valueOf(DesignTokens.Fg.BRAND)
            banner.progressBackgroundTintList = ColorStateList.valueOf(DesignTokens.Bg.CONTROL)
            banner.indeterminateTintList = ColorStateList.valueOf(DesignTokens.Fg.SECONDARY)
            return
        }
        if (banner is ViewGroup) for (i in 0 until banner.childCount) determinateProgressRole(banner.getChildAt(i))
    }

    private fun showInstall(r: Request, file: File) {
        val artifact = r.artifact ?: return
        dialog = AlertDialog.Builder(activity).setCustomTitle(updateTitle("AppShare update ready"))
            .setMessage("Install AppShare ${artifact.versionName} (${artifact.build})? Android will ask you to confirm.")
            .setPositiveButton(INSTALL_UPDATE) { _, _ -> install(r, file) }
            .setNegativeButton("Discard") { _, _ -> cancel(r) }
            .setOnCancelListener { cancel(r) }.showSheet()
            .withPrimary()
    }

    private fun install(r: Request, file: File) {
        if (verified?.first !== r || preparingInstall || UpdateInstallReceiver.installing) return
        if (!installAllowed(r)) { retire(); return }
        if (!activity.packageManager.canRequestPackageInstalls()) {
            awaitingPermission = true
            try {
                activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}")))
            } catch (_: Exception) {
                awaitingPermission = false
                tell("Android couldn’t open the app installation settings.")
                showInstall(r, file)
            }
            return
        }
        preparingInstall = true
        installOfferedAt?.let { started ->
            Log.i("AppShareUpdate", "install_requested consent_elapsed_ms=${SystemClock.elapsedRealtime() - started}")
        }
        dialog?.dismiss()
        val installer = activity.packageManager.packageInstaller
        io.execute {
            var id: Int? = null
            try {
                val verificationStarted = SystemClock.elapsedRealtime()
                check(validArchive(r, file))
                Log.i("AppShareUpdate", "install_verification_complete elapsed_ms=${SystemClock.elapsedRealtime() - verificationStarted}")
                val stagingStarted = SystemClock.elapsedRealtime()
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                    setAppPackageName(activity.packageName)
                    setSize(file.length())
                    if (android.os.Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
                }
                val prepared = installer.createSession(params)
                id = prepared
                installer.openSession(prepared).use { session ->
                    session.openWrite("AppShare.apk", 0, file.length()).use { output ->
                        file.inputStream().use { it.copyTo(output, FileTransfer.CHUNK_SIZE) }
                        session.fsync(output)
                    }
                }
                Log.i("AppShareUpdate", "installer_staged elapsed_ms=${SystemClock.elapsedRealtime() - stagingStarted}")
                main.post { commitInstall(installer, prepared, r) }
            } catch (_: Exception) {
                id?.let { abandon(installer, it) }
                main.post { failInstall(r) }
            }
        }
    }

    /** Run the final foreground and connection check beside the commit, after staging off-main. */
    private fun commitInstall(installer: PackageInstaller, id: Int, r: Request) {
        if (!installAllowed(r) || !UpdateInstallReceiver.begin(activity, id)) {
            abandon(installer, id)
            failInstall(r)
            return
        }
        try {
            val intent = Intent(activity, UpdateInstallReceiver::class.java)
            val flags = android.app.PendingIntent.FLAG_UPDATE_CURRENT or android.app.PendingIntent.FLAG_MUTABLE
            val result = android.app.PendingIntent.getBroadcast(activity, id, intent, flags)
            val started = SystemClock.elapsedRealtime()
            installer.openSession(id).use { it.commit(result.intentSender) }
            Log.i("AppShareUpdate", "installer_commit_submitted elapsed_ms=${SystemClock.elapsedRealtime() - started}")
            retire()
        } catch (_: Exception) {
            UpdateInstallReceiver.finish(activity, id)
            abandon(installer, id)
            failInstall(r)
        }
    }

    private fun failInstall(r: Request) {
        if (request !== r) return
        retire()
        tell("Android couldn’t prepare this AppShare update.")
    }

    private fun installAllowed(r: Request): Boolean =
        !closed && foreground && verified?.first === r && current() === r.owner && ready() && offered(r.owner) &&
            r.owner.windowList?.locked != true && r.owner.windowList?.offConsole != true

    private fun offered(owner: Session): Boolean = owner.windowList?.galaxyUpdate == AppUpdate.GENERATION

    private fun abandon(installer: PackageInstaller, id: Int) {
        try { installer.abandonSession(id) } catch (_: Exception) {}
    }

    fun onResume() {
        foreground = true
        if (UpdateInstallReceiver.recoverInterrupted(activity)) {
            tell("The previous update was interrupted. Check for an update again.")
        }
        UpdateInstallReceiver.attach(activity, presentConsent)
        if (!awaitingPermission) return
        awaitingPermission = false
        val (r, file) = verified ?: return
        if (!installAllowed(r)) {
            retire()
            tell("Connect to your Mac and download the update again.")
        } else if (activity.packageManager.canRequestPackageInstalls()) install(r, file)
        else showInstall(r, file)
    }

    fun onBackground() {
        foreground = false
        UpdateInstallReceiver.detach(presentConsent)
        if (!awaitingPermission && request != null) retire()
    }

    fun onSessionChanged(owner: Session?) {
        if (request?.owner?.let { it !== owner } == true) retire()
    }

    fun onLocked() {
        retire()
    }

    fun shutdown() {
        closed = true
        UpdateInstallReceiver.detach(presentConsent)
        retire()
        io.shutdown()
    }

    private fun cancel(r: Request) {
        if (request === r) retire()
    }

    private fun retire() {
        val id = request?.id
        clear()
        if (id != null) discard(id)
    }

    private fun clear() {
        request?.takeIf { it.downloading }?.let { retired ->
            if (retiredDownloads.size >= 32) retiredDownloads.remove(retiredDownloads.first())
            retiredDownloads.add(retired.id)
        }
        request = null
        awaitingPermission = false
        preparingInstall = false
        installOfferedAt = null
        acceptedAt = null
        acceptedId = null
        verified = null
        dismissProgress()
        main.removeCallbacks(timeout)
        dialog?.setOnCancelListener(null)
        dialog?.dismiss()
        dialog = null
    }

    @Suppress("DEPRECATION")
    private fun ownPackage() = activity.packageManager.getPackageInfo(activity.packageName, PackageManager.GET_SIGNING_CERTIFICATES)

    @Suppress("DEPRECATION")
    private fun validArchive(r: Request, file: File): Boolean = try {
        val a = r.artifact ?: return false
        if (!file.isFile || file.length() != a.size) return false
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val bytes = ByteArray(FileTransfer.CHUNK_SIZE)
            while (true) {
                val count = input.read(bytes)
                if (count < 0) break
                digest.update(bytes, 0, count)
            }
        }
        if (hex(digest.digest()) != a.sha256) return false
        val actual = activity.packageManager.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES) ?: return false
        val installed = ownPackage()
        if (actual.packageName != activity.packageName) return false
        val ours = installed.signingInfo?.apkContentsSigners?.map { hex(it.toByteArray()) }?.toSet() ?: emptySet()
        val theirs = actual.signingInfo?.apkContentsSigners?.map { hex(it.toByteArray()) }?.toSet() ?: emptySet()
        a.canInstall(activity.packageName, installed.longVersionCode, actual.versionName, actual.longVersionCode, ours, theirs)
    } catch (_: Exception) { false }

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 255) }

    companion object {
        /** The brand badge's word on the update sheets. */
        const val UPDATE_BADGE = "Update"
        /** The install sheet's one primary. */
        const val INSTALL_UPDATE = "Install Update"
    }
}
