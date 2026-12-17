package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.ContentResolver
import android.content.Intent
import android.content.res.ColorStateList
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.SystemClock
import android.provider.DocumentsContract
import android.text.TextUtils
import android.text.format.Formatter
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import sill.protocol.DesignTokens
import sill.protocol.FileReceiveSession
import sill.protocol.FileTransfer
import sill.protocol.Session
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * MainActivity-owned controller for explicit Mac → Galaxy single-file reception (kind 209).
 *
 * Enforces explicit acceptance, private app-cache staging, bounded off-main-thread writes and
 * SHA-256 verification, Android system save picker (`ACTION_CREATE_DOCUMENT`) with zero storage
 * permissions, and deterministic cleanup on decline, cancel, background, lock, revoke, or disconnect.
 */
internal class FileTransferHost(
    private val activity: Activity,
    private val main: Handler,
    private val requestSaveCode: Int,
    savedInstanceState: Bundle?,
    private val macName: () -> String,
    private val isForeground: () -> Boolean,
    private val isLocked: () -> Boolean,
    private val tell: (String) -> Unit,
    private val acceptsUpdate: (Session, FileTransfer.Offer) -> Boolean = { _, _ -> false },
    private val receivedUpdate: (Session, FileTransfer.Offer, File) -> Boolean = { _, _, _ -> false },
    private val updateOwns: (String) -> Boolean = { false },
    private val updateVersion: (String) -> String?,
    private val onProgressChanged: () -> Unit,
    private val dialogPane: () -> android.graphics.Rect?,
    /** Whether a stream view can dock [card]. When it can't, done and failed fall back to a toast or [tell]. */
    private val canDock: () -> Boolean = { true },
) {
    private class StagingWriter(val id: String, val file: File) {
        val stream = BufferedOutputStream(FileOutputStream(file), FileTransfer.CHUNK_SIZE)
        val digest: MessageDigest = MessageDigest.getInstance("SHA-256")
        var bytesWritten = 0L
        var closed = false

        fun closeQuietly() {
            if (closed) return
            closed = true
            try { stream.close() } catch (_: Exception) {}
        }
    }

    private val state = FileReceiveSession()
    private val saveGuard = FileSaveGuard<Uri>(
        restoredPickerPending = savedInstanceState?.getBoolean(STATE_SAVE_PICKER_PENDING, false) == true,
    )
    private val stagingDir = File(activity.cacheDir, "file-transfer-staging")
    private val io = Executors.newSingleThreadExecutor { r ->
        Thread(r, "appshare-file-rx").apply { isDaemon = true }
    }

    private var boundSession: Session? = null
    private var transferSession: Session? = null
    private var stagedFile: File? = null
    private var activeWriter: StagingWriter? = null

    private var offerDialog: AlertDialog? = null
    var progressBanner: GalaxyTransferBanner? = null
        private set
    /** The done or failed banner (C14) that takes the transfer card's place. */
    private var outcomeBanner: View? = null
    private val outcomeExpiry = Runnable { clearOutcome() }
    private var savePromptDialog: AlertDialog? = null
    private var savingDialog: AlertDialog? = null
    private var timeoutTick: Runnable? = null

    /** What StreamView docks: the live transfer card, else the done or failed banner. */
    val card: View? get() = progressBanner ?: outcomeBanner

    init {
        io.execute { wipeStagingDirectory() }
    }

    fun onSaveInstanceState(outState: Bundle) {
        if (saveGuard.pickerPending) {
            outState.putBoolean(STATE_SAVE_PICKER_PENDING, true)
        }
    }

    fun onSessionChanged(next: Session?, revoked: Boolean) {
        if (boundSession !== next) clearOutcome()
        boundSession = next
        val owner = transferSession
        if (owner != null && owner !== next) {
            val effect = state.onDisconnect(revoked = revoked)
            if (effect.deleteStaging) {
                saveGuard.cancelActiveCopy()?.let { deleteFailedDestinationAsync(it, destinationOpened = true) }
                discardStaging()
            }
            if (state.phase is FileReceiveSession.Phase.Idle) {
                transferSession = null
                cancelTimeout()
                dismissAllDialogs()
            }
        }
    }

    fun onResume() {
        val verified = state.phase as? FileReceiveSession.Phase.Verified ?: return
        if (updateOwns(verified.offer.id)) return
        if (isForeground() && !activity.isFinishing && !activity.isDestroyed && savePromptDialog?.isShowing != true) {
            showSavePromptDialog(verified.offer)
        }
    }

    fun onBackground() {
        val owner = transferSession
        val wasInFlight = state.phase is FileReceiveSession.Phase.Offered ||
            state.phase is FileReceiveSession.Phase.Receiving
        val effect = state.onBackground()
        sendMessages(owner, effect.outgoing)
        if (effect.deleteStaging) discardStaging()
        if (wasInFlight) {
            transferSession = null
            cancelTimeout()
            dismissOfferDialog()
            dismissProgressBanner()
        }
    }

    fun onMacLocked() {
        val phase = state.phase
        if (phase !is FileReceiveSession.Phase.Offered && phase !is FileReceiveSession.Phase.Receiving) return
        val owner = transferSession
        val effect = state.cancelActive(FileTransfer.REASON_LOCKED)
        sendMessages(owner, effect.outgoing)
        if (effect.deleteStaging) discardStaging()
        transferSession = null
        cancelTimeout()
        dismissOfferDialog()
        dismissProgressBanner()
    }

    fun onWire(session: Session, payload: ByteArray) {
        if (boundSession !== session) return
        val message = FileTransfer.parse(payload) ?: return
        val now = SystemClock.uptimeMillis()
        when (message) {
            is FileTransfer.Message.OfferMsg -> handleOffer(session, message.offer, now)
            is FileTransfer.Message.ChunkMsg -> handleChunk(session, message.chunk, now)
            is FileTransfer.Message.CancelMsg -> handleRemoteCancel(session, message.cancel)
            is FileTransfer.Message.AcceptMsg,
            is FileTransfer.Message.AckMsg,
            is FileTransfer.Message.CompleteMsg -> Unit
        }
    }

    fun onSavePickerResult(resultCode: Int, uri: Uri?) {
        val ownedPickerResult = saveGuard.consumePickerResult()
        val current = state.phase as? FileReceiveSession.Phase.Saving
        val file = stagedFile
        if (current == null) {
            // Orphan successful picker result after revoke, Activity recreation, or process-bounce:
            // the picker may have returned an existing destination, so only clean up an empty one.
            if (ownedPickerResult && resultCode == Activity.RESULT_OK && uri != null) {
                deleteFailedDestinationAsync(uri)
            }
            return
        }
        val offer = current.offer
        val destination = uri?.takeIf {
            ownedPickerResult && resultCode == Activity.RESULT_OK && isOwnedDocumentUri(it)
        }
        if (file == null || !file.exists()) {
            if (destination != null) deleteFailedDestinationAsync(destination)
            finishSaveFailure(offer.id, FileSaveGuard.CopyOutcome.CANT_SAVE)
            return
        }
        if (destination == null) {
            // Return to Verified so Save… can be retried without another transfer.
            if (state.cancelSaving(offer.id) && isForeground() && !activity.isFinishing && !activity.isDestroyed) {
                showSavePromptDialog(offer)
            }
            return
        }
        val (copy, supersededUri) = saveGuard.beginCopy(offer.id, destination)
        if (supersededUri != null) deleteFailedDestinationAsync(supersededUri, destinationOpened = true)
        showSavingDialog(offer.name)
        io.execute {
            activeWriter?.closeQuietly()
            activeWriter = null
            var outcome = copyStagedFile(file, destination, copy)
            if (outcome == FileSaveGuard.CopyOutcome.SUCCESS) {
                if (!saveGuard.markCopyFinishedOnWorker(copy)) {
                    outcome = FileSaveGuard.CopyOutcome.CANCELLED
                }
            }
            if (outcome != FileSaveGuard.CopyOutcome.SUCCESS) {
                saveGuard.markCopyFailedOnWorker(copy)
                deleteFailedDestination(destination, destinationOpened = copy.destinationOpened)
            }
            file.delete()
            main.post {
                when (outcome) {
                    FileSaveGuard.CopyOutcome.SUCCESS -> {
                        if (!saveGuard.commitOnMain(copy)) return@post
                    }
                    FileSaveGuard.CopyOutcome.CANCELLED -> {
                        saveGuard.finishFailedOnMain(copy)
                        return@post
                    }
                    FileSaveGuard.CopyOutcome.CANT_SAVE,
                    FileSaveGuard.CopyOutcome.NO_ROOM -> {
                        if (saveGuard.finishFailedOnMain(copy)) finishSaveFailure(offer.id, outcome)
                        return@post
                    }
                }
                dismissSavingDialog()
                state.finishSaving(offer.id)
                if (stagedFile == file) stagedFile = null
                transferSession = null
                showOutcome(AppShareStatus.SUCCESS, "Saved ${offer.name}")
            }
        }
    }

    private fun finishSaveFailure(id: String, outcome: FileSaveGuard.CopyOutcome) {
        val reason = outcome.reason ?: return
        val sentence = outcome.sentence ?: return
        if ((state.phase as? FileReceiveSession.Phase.Saving)?.offer?.id != id) return
        sendMessages(transferSession, listOf(FileTransfer.Message.CancelMsg(FileTransfer.Cancel(id, reason))))
        state.finishSaving(id)
        discardStaging()
        transferSession = null
        dismissSavingDialog()
        showOutcome(AppShareStatus.ERROR, sentence)
    }

    fun shutdown() {
        cancelTimeout()
        dismissAllDialogs()
        main.removeCallbacks(outcomeExpiry)
        outcomeBanner = null
        val uriToDelete = saveGuard.cancelActiveCopy()
        state.cancelActive(FileTransfer.REASON_CANCELLED)
        boundSession = null
        transferSession = null
        stagedFile = null
        try {
            io.execute {
                activeWriter?.closeQuietly()
                activeWriter = null
                if (uriToDelete != null) deleteFailedDestination(uriToDelete, destinationOpened = true)
                wipeStagingDirectory()
            }
        } catch (_: Exception) {}
        io.shutdown()
    }

    private fun handleOffer(session: Session, offer: FileTransfer.Offer, now: Long) {
        val paired = session.target.pin != null && !session.target.plain
        val fg = isForeground() && !activity.isFinishing && !activity.isDestroyed
        val locked = isLocked()
        val effect = state.onOffer(offer, paired = paired, foreground = fg, locked = locked, nowMs = now)
        sendMessages(session, effect.outgoing)
        val offered = state.phase as? FileReceiveSession.Phase.Offered
        if (offered != null && offered.offer.id == offer.id) {
            transferSession = session
            scheduleTimeout()
            if (updateOwns(offer.id)) {
                if (acceptsUpdate(session, offer)) acceptOffer(offer) else declineOffer(offer.id)
            } else {
                showOfferDialog(offer)
            }
        }
    }

    private fun handleChunk(session: Session, chunk: FileTransfer.Chunk, now: Long) {
        if (transferSession !== session) return
        val effect = state.onChunk(chunk, now)
        sendMessages(session, effect.outgoing)
        if (effect.deleteStaging) {
            discardStaging()
            transferSession = null
            cancelTimeout()
            dismissProgressBanner()
            if (!activity.isFinishing && !activity.isDestroyed) showOutcome(AppShareStatus.ERROR, "File transfer stopped.")
            return
        }
        val toStage = effect.stageChunk ?: return
        val receiving = state.phase as? FileReceiveSession.Phase.Receiving ?: return
        val offer = receiving.offer
        val expectedId = offer.id
        val expectedSize = offer.size
        io.execute {
            val writer = activeWriter
            if (writer == null || writer.id != expectedId || writer.closed) return@execute
            var error = false
            var written = 0L
            var finalSha: String? = null
            try {
                writer.stream.write(toStage.data)
                writer.digest.update(toStage.data)
                writer.bytesWritten += toStage.data.size.toLong()
                written = writer.bytesWritten
                if (written == expectedSize) {
                    writer.stream.flush()
                    writer.closeQuietly()
                    finalSha = hex(writer.digest.digest())
                }
            } catch (_: Exception) {
                error = true
                writer.closeQuietly()
                writer.file.delete()
                if (activeWriter === writer) activeWriter = null
            }
            main.post {
                if (transferSession !== session) return@post
                val live = state.phase as? FileReceiveSession.Phase.Receiving
                if (live == null || live.offer.id != expectedId) return@post
                if (error) {
                    val fail = state.onStorageError(expectedId)
                    sendMessages(session, fail.outgoing)
                    discardStaging()
                    transferSession = null
                    cancelTimeout()
                    dismissProgressBanner()
                    if (!activity.isFinishing && !activity.isDestroyed) {
                        showOutcome(AppShareStatus.ERROR, "Couldn’t receive the file due to a storage error.")
                    }
                    return@post
                }
                val done = state.noteChunkStaged(expectedId, written, finalSha, SystemClock.uptimeMillis())
                sendMessages(session, done.outgoing)
                if (done.deleteStaging) {
                    discardStaging()
                    transferSession = null
                    cancelTimeout()
                    dismissProgressBanner()
                    if (!activity.isFinishing && !activity.isDestroyed) {
                        showOutcome(AppShareStatus.ERROR, "The received file couldn’t be verified.")
                    }
                    return@post
                }
                when (val next = state.phase) {
                    is FileReceiveSession.Phase.Receiving -> progressBanner?.setProgress(next.receivedBytes, next.offer.size)
                    is FileReceiveSession.Phase.Verified -> {
                        cancelTimeout()
                        dismissProgressBanner()
                        finishVerified(session, next.offer)
                    }
                    else -> Unit
                }
            }
        }
    }

    private fun handleRemoteCancel(session: Session, cancel: FileTransfer.Cancel) {
        if (transferSession !== session) return
        val wasActive = state.phase is FileReceiveSession.Phase.Offered ||
            state.phase is FileReceiveSession.Phase.Receiving
        val effect = state.onRemoteCancel(cancel)
        if (effect.deleteStaging) discardStaging()
        if (wasActive && state.phase is FileReceiveSession.Phase.Idle) {
            transferSession = null
            cancelTimeout()
            dismissOfferDialog()
            dismissProgressBanner()
            if (isForeground() && !activity.isFinishing && !activity.isDestroyed) {
                val msg = when (cancel.reason) {
                    FileTransfer.REASON_LOCKED -> "${macName()} locked before the transfer finished."
                    FileTransfer.REASON_TIMEOUT -> "The file transfer timed out."
                    FileTransfer.REASON_CANCELLED -> "${macName()} cancelled the file transfer."
                    else -> "File transfer stopped."
                }
                showOutcome(AppShareStatus.ERROR, msg)
            }
        }
    }

    private fun acceptOffer(offer: FileTransfer.Offer) {
        dismissOfferDialog()
        val session = transferSession
        if (session == null || boundSession !== session || session.isEnded || !isForeground() || isLocked()) {
            declineOffer(offer.id)
            return
        }
        val file = File(stagingDir, "incoming-${offer.id}.tmp")
        val effect = state.accept(offer.id, SystemClock.uptimeMillis())
        when (state.phase) {
            is FileReceiveSession.Phase.Receiving -> {
                stagedFile = file
                io.execute {
                    activeWriter?.closeQuietly()
                    activeWriter = null
                    try {
                        stagingDir.mkdirs()
                        activeWriter = StagingWriter(offer.id, file)
                    } catch (_: Exception) {
                        file.delete()
                        main.post {
                            if (transferSession !== session) return@post
                            val fail = state.onStorageError(offer.id)
                            sendMessages(session, fail.outgoing)
                            discardStaging()
                            transferSession = null
                            cancelTimeout()
                            dismissProgressBanner()
                            if (!activity.isFinishing && !activity.isDestroyed) {
                                showOutcome(AppShareStatus.ERROR, "Couldn’t prepare temporary storage for the file.")
                            }
                        }
                    }
                }
                sendMessages(session, effect.outgoing)
                showProgressBanner(offer)
            }
            is FileReceiveSession.Phase.Verified -> {
                stagedFile = file
                io.execute {
                    var ok = false
                    try {
                        stagingDir.mkdirs()
                        FileOutputStream(file).use {}
                        ok = true
                    } catch (_: Exception) {
                        file.delete()
                    }
                    main.post {
                        if (transferSession !== session || state.phase !is FileReceiveSession.Phase.Verified) return@post
                        if (!ok) {
                            val fail = state.cancelActive(FileTransfer.REASON_STORAGE)
                            sendMessages(session, fail.outgoing)
                            discardStaging()
                            transferSession = null
                            cancelTimeout()
                            if (!activity.isFinishing && !activity.isDestroyed) {
                                showOutcome(AppShareStatus.ERROR, "Couldn’t prepare temporary storage for the file.")
                            }
                            return@post
                        }
                        sendMessages(session, effect.outgoing)
                        cancelTimeout()
                        finishVerified(session, offer)
                    }
                }
            }
            else -> {
                sendMessages(session, effect.outgoing)
                if (effect.deleteStaging) discardStaging()
                transferSession = null
                cancelTimeout()
            }
        }
    }

    private fun declineOffer(id: String) {
        dismissOfferDialog()
        val owner = transferSession
        val effect = state.decline(id)
        sendMessages(owner, effect.outgoing)
        if (state.phase is FileReceiveSession.Phase.Idle) {
            transferSession = null
            cancelTimeout()
        }
    }

    fun receiving(id: String): Boolean =
        (state.phase as? FileReceiveSession.Phase.Receiving)?.offer?.id == id

    fun cancelUpdate(id: String) {
        val activeId = when (val phase = state.phase) {
            is FileReceiveSession.Phase.Offered -> phase.offer.id
            is FileReceiveSession.Phase.Receiving -> phase.offer.id
            is FileReceiveSession.Phase.Verified -> phase.offer.id
            is FileReceiveSession.Phase.Saving -> phase.offer.id
            FileReceiveSession.Phase.Idle -> null
        }
        if (id == activeId) cancelActiveByUser()
    }

    private fun cancelActiveByUser() {
        dismissOfferDialog()
        dismissProgressBanner()
        dismissSavePromptDialog()
        dismissSavingDialog()
        saveGuard.cancelActiveCopy()?.let { deleteFailedDestinationAsync(it, destinationOpened = true) }
        val owner = transferSession
        val effect = state.cancelActive(FileTransfer.REASON_CANCELLED)
        sendMessages(owner, effect.outgoing)
        if (effect.deleteStaging) discardStaging()
        transferSession = null
        cancelTimeout()
    }

    private fun finishVerified(session: Session, offer: FileTransfer.Offer) {
        val file = stagedFile
        if (file != null && receivedUpdate(session, offer, file)) return
        launchSavePickerOrPrompt(offer)
    }

    private fun launchSavePickerOrPrompt(offer: FileTransfer.Offer) {
        if (!isForeground() || activity.isFinishing || activity.isDestroyed) return
        if (saveGuard.hasActiveCopy) return
        if (!state.beginSaving(offer.id)) return
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = offer.mimeType ?: "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, offer.name)
        }
        saveGuard.onPickerLaunched()
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, requestSaveCode)
        } catch (_: Exception) {
            saveGuard.onPickerLaunchFailed()
            finishSaveFailure(offer.id, FileSaveGuard.CopyOutcome.CANT_SAVE)
        }
    }

    private fun copyStagedFile(
        file: File,
        uri: Uri,
        copy: FileSaveGuard.ActiveCopy<Uri>,
    ): FileSaveGuard.CopyOutcome {
        if (!copy.isRunning) return FileSaveGuard.CopyOutcome.CANCELLED
        val outStream = try {
            // Use "wt" for provider-independent truncation across DocumentsProvider implementations.
            activity.contentResolver.openOutputStream(uri, "wt")
        } catch (error: Exception) {
            return if (copy.isRunning) FileSaveGuard.CopyOutcome.fromException(error)
            else FileSaveGuard.CopyOutcome.CANCELLED
        } ?: return FileSaveGuard.CopyOutcome.CANT_SAVE
        copy.destinationOpened = true

        return try {
            outStream.use { dst ->
                FileInputStream(file).use { src ->
                    val buf = ByteArray(FileTransfer.CHUNK_SIZE)
                    while (true) {
                        if (!copy.isRunning) return FileSaveGuard.CopyOutcome.CANCELLED
                        val n = src.read(buf)
                        if (n < 0) break
                        dst.write(buf, 0, n)
                    }
                }
                if (!copy.isRunning) return FileSaveGuard.CopyOutcome.CANCELLED
                dst.flush()
            }
            if (copy.isRunning) FileSaveGuard.CopyOutcome.SUCCESS
            else FileSaveGuard.CopyOutcome.CANCELLED
        } catch (error: Exception) {
            if (copy.isRunning) FileSaveGuard.CopyOutcome.fromException(error)
            else FileSaveGuard.CopyOutcome.CANCELLED
        }
    }

    /** Fences cleanup strictly to a `content://` document URI owned by our `ACTION_CREATE_DOCUMENT` launch. */
    private fun isOwnedDocumentUri(uri: Uri): Boolean =
        uri.scheme == ContentResolver.SCHEME_CONTENT &&
            DocumentsContract.isDocumentUri(activity, uri)

    private fun deleteFailedDestination(uri: Uri, destinationOpened: Boolean): Boolean {
        if (!isOwnedDocumentUri(uri)) return false
        return try {
            val resolver = activity.contentResolver
            // Some pickers let the user replace an existing file. Before opening our
            // truncating stream, only delete a destination the provider confirms is empty.
            if (!destinationOpened) {
                val sizeColumn = DocumentsContract.Document.COLUMN_SIZE
                val empty = resolver.query(uri, arrayOf(sizeColumn), null, null, null)?.use { cursor ->
                    val index = cursor.getColumnIndex(sizeColumn)
                    index >= 0 && cursor.moveToFirst() && !cursor.isNull(index) && cursor.getLong(index) == 0L
                }
                if (empty != true) return false
            }
            DocumentsContract.deleteDocument(resolver, uri)
        } catch (_: SecurityException) {
            false
        } catch (_: UnsupportedOperationException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun deleteFailedDestinationAsync(uri: Uri, destinationOpened: Boolean = false) {
        if (!isOwnedDocumentUri(uri)) return
        try {
            io.execute { deleteFailedDestination(uri, destinationOpened) }
        } catch (_: Exception) {
            // Executor already shut down; never perform DocumentsContract IPC on the UI thread.
        }
    }

    /** The incoming offer: a radius.lg card sheet with the file, Decline (secondary) and Accept (the one primary). */
    private fun showOfferDialog(offer: FileTransfer.Offer) {
        dismissOfferDialog()
        clearOutcome()
        if (activity.isFinishing || activity.isDestroyed) return
        val title = "Receive file from ${macName()}?"
        val body = sheetBody(
            title, offer, note = "You’ll choose where to save it after it finishes downloading.",
            secondary = button("Decline", ButtonHierarchy.SECONDARY) { declineOffer(offer.id) },
            primary = button("Accept", ButtonHierarchy.PRIMARY) { acceptOffer(offer) },
        )
        val dialog = AlertDialog.Builder(activity)
            .setView(ScrollView(activity).apply { addView(body) })
            .setOnCancelListener { declineOffer(offer.id) }
            .create()
        dialog.window?.setTitle(title)
        offerDialog = dialog
        showCard(dialog)
    }

    private fun showProgressBanner(offer: FileTransfer.Offer) {
        dismissProgressBanner()
        clearOutcome()
        if (activity.isFinishing || activity.isDestroyed) return
        val version = updateVersion(offer.id)
        progressBanner = GalaxyTransferBanner(
            activity,
            title = if (version != null) "Downloading AppShare update" else "Receiving file",
            detail = version ?: offer.name,
            status = "",
            cancelLabel = "Cancel",
            cancelDescription = if (version != null) "Cancel update download" else "Cancel file download",
            onCancel = ::cancelActiveByUser,
        ).apply { setProgress(received = 0, total = offer.size) }
        onProgressChanged()
    }

    private fun showSavePromptDialog(offer: FileTransfer.Offer) {
        dismissSavePromptDialog()
        if (activity.isFinishing || activity.isDestroyed) return
        val title = "File ready"
        val body = sheetBody(
            title, offer, note = "${offer.name} is ready to save.",
            secondary = button("Discard", ButtonHierarchy.SECONDARY) { cancelActiveByUser() },
            primary = button("Save…", ButtonHierarchy.PRIMARY) {
                dismissSavePromptDialog()
                launchSavePickerOrPrompt(offer)
            },
        )
        val dialog = AlertDialog.Builder(activity)
            .setView(ScrollView(activity).apply { addView(body) })
            .setOnCancelListener { cancelActiveByUser() }
            .create()
        dialog.window?.setTitle(title)
        savePromptDialog = dialog
        showCard(dialog)
    }

    /** Saving: the same card with a C13 spinner in fg.secondary beside the words. No buttons. */
    private fun showSavingDialog(name: String) {
        dismissSavingDialog()
        if (activity.isFinishing || activity.isDestroyed) return
        val title = "Saving file"
        val box = sheetColumn()
        box.addView(sheetTitle(title))
        box.addView(LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            val side = dp(DesignTokens.Component.Icon.MD_DP)
            addView(ProgressBar(activity, null, android.R.attr.progressBarStyleSmall).apply {
                isIndeterminate = true
                indeterminateTintList = ColorStateList.valueOf(DesignTokens.Fg.SECONDARY)
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(side, side))
            addView(TextView(activity).apply {
                setTextColor(DesignTokens.Text.SECONDARY)
                GalaxyType.CALLOUT.style(this)
                text = "Saving $name…"
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(DesignTokens.Space.SM_DP)
            })
        }, lp(top = DesignTokens.Space.MD_DP))
        val dialog = AlertDialog.Builder(activity)
            .setView(ScrollView(activity).apply { addView(box) })
            .setCancelable(false)
            .create()
        dialog.window?.setTitle(title)
        savingDialog = dialog
        showCard(dialog)
    }

    /** A file sheet presented as the C8 card: bg.surface at radius.lg with a border.primary outline. */
    private fun showCard(dialog: AlertDialog) {
        GalaxyChrome.show(dialog, sheet = true, anchor = activity.window.decorView, workspace = dialogPane,
            radiusDp = DesignTokens.Radius.LG_DP, outlined = true)
    }

    private fun sheetColumn() = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        val pad = dp(DesignTokens.Space.LG_DP)
        setPadding(pad, pad, pad, pad)
    }

    private fun sheetTitle(title: String) = TextView(activity).apply {
        setTextColor(DesignTokens.Text.PRIMARY)
        GalaxyType.TITLE.style(this)
        isAccessibilityHeading = true
        text = title
    }

    /**
     * The C9 body: title, the file (featured icon C12, name in headline, size in mono caption), the note in
     * callout, then the action row with [secondary] leading and the one [primary] trailing.
     */
    private fun sheetBody(title: String, offer: FileTransfer.Offer, note: String, secondary: Button, primary: Button): View {
        val box = sheetColumn()
        box.addView(sheetTitle(title))
        box.addView(LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
            val glyph = ViewerIcon(ViewerGlyph.FILE, dp(DesignTokens.Component.FeaturedIcon.GLYPH_MD_DP), AppShareTone.BRAND.featured.mark)
            addView(GalaxyStyles.featuredIcon(activity, glyph, GalaxyStyles.FeaturedSize.MD, brand = true),
                LinearLayout.LayoutParams(wrap, wrap))
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(TextView(activity).apply {
                    setTextColor(DesignTokens.Text.PRIMARY)
                    GalaxyType.HEADLINE.style(this)
                    text = offer.name
                    maxLines = 3
                    ellipsize = TextUtils.TruncateAt.MIDDLE
                })
                addView(TextView(activity).apply {
                    setTextColor(DesignTokens.Text.SECONDARY)
                    GalaxyType.MONO_CAPTION.style(this)
                    text = Formatter.formatShortFileSize(activity, offer.size)
                }, lp(top = DesignTokens.Layout.LINE_GAP_DP))
            }, LinearLayout.LayoutParams(0, wrap, 1f).apply { marginStart = dp(DesignTokens.Layout.ICON_GAP_DP) })
        }, lp(top = DesignTokens.Space.LG_DP))
        box.addView(TextView(activity).apply {
            setTextColor(DesignTokens.Text.SECONDARY)
            GalaxyType.CALLOUT.style(this)
            text = note
        }, lp(top = DesignTokens.Space.MD_DP))
        box.addView(LinearLayout(activity).apply {
            val gap = dp(DesignTokens.Space.SM_DP)
            addView(secondary, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = gap / 2 })
            addView(primary, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = gap / 2 })
        }, lp(top = DesignTokens.Space.XL_DP))
        return box
    }

    /** Done or failed as a C14 banner with words. Success leaves after 4 s; an error stays until Dismiss. */
    private fun showOutcome(status: AppShareStatus, message: String) {
        main.removeCallbacks(outcomeExpiry)
        outcomeBanner = null
        if (activity.isFinishing || activity.isDestroyed) return
        if (!canDock()) {
            if (status == AppShareStatus.ERROR) tell(message)
            else Toast.makeText(activity, message, Toast.LENGTH_SHORT).show()
            onProgressChanged()
            return
        }
        val dismiss = if (status == AppShareStatus.ERROR) {
            button("Dismiss", ButtonHierarchy.TERTIARY, ButtonSize.SM) { clearOutcome() }
        } else null
        outcomeBanner = GalaxyStyles.statusBanner(activity, status, message, dismiss)
        if (status != AppShareStatus.ERROR) main.postDelayed(outcomeExpiry, GalaxyStyles.TOAST_MS)
        onProgressChanged()
    }

    private fun clearOutcome() {
        main.removeCallbacks(outcomeExpiry)
        if (outcomeBanner == null) return
        outcomeBanner = null
        onProgressChanged()
    }

    private fun scheduleTimeout() {
        cancelTimeout()
        val tick = object : Runnable {
            override fun run() {
                if (state.phase !is FileReceiveSession.Phase.Offered &&
                    state.phase !is FileReceiveSession.Phase.Receiving
                ) {
                    timeoutTick = null
                    return
                }
                val owner = transferSession
                val effect = state.checkTimeout(SystemClock.uptimeMillis())
                if (effect.outgoing.isNotEmpty() || effect.deleteStaging) {
                    sendMessages(owner, effect.outgoing)
                    if (effect.deleteStaging) discardStaging()
                    transferSession = null
                    timeoutTick = null
                    dismissOfferDialog()
                    dismissProgressBanner()
                    if (isForeground() && !activity.isFinishing && !activity.isDestroyed) {
                        showOutcome(AppShareStatus.ERROR, "File transfer timed out.")
                    }
                    return
                }
                main.postDelayed(this, 1_000L)
            }
        }
        timeoutTick = tick
        main.postDelayed(tick, 1_000L)
    }

    private fun cancelTimeout() {
        timeoutTick?.let { main.removeCallbacks(it) }
        timeoutTick = null
    }

    private fun sendMessages(session: Session?, messages: List<FileTransfer.Message>) {
        if (session == null || messages.isEmpty()) return
        for (msg in messages) {
            val bytes = FileTransfer.encode(msg) ?: continue
            session.sendFileTransfer(bytes) { boundSession === session && !session.isEnded }
        }
    }

    private fun discardStaging() {
        val file = stagedFile
        stagedFile = null
        try {
            io.execute {
                activeWriter?.closeQuietly()
                activeWriter = null
                file?.delete()
            }
        } catch (_: Exception) {
            file?.delete()
        }
    }

    private fun wipeStagingDirectory() {
        val files = stagingDir.listFiles() ?: return
        for (f in files) {
            try { f.delete() } catch (_: Exception) {}
        }
    }

    private fun dismissOfferDialog() {
        val d = offerDialog
        offerDialog = null
        d?.setOnCancelListener(null)
        d?.dismiss()
    }

    private fun dismissProgressBanner() {
        if (progressBanner == null) return
        progressBanner = null
        onProgressChanged()
    }

    private fun dismissSavePromptDialog() {
        val d = savePromptDialog
        savePromptDialog = null
        d?.setOnCancelListener(null)
        d?.dismiss()
    }

    private fun dismissSavingDialog() {
        val d = savingDialog
        savingDialog = null
        d?.dismiss()
    }

    private fun dismissAllDialogs() {
        dismissOfferDialog()
        dismissProgressBanner()
        dismissSavePromptDialog()
        dismissSavingDialog()
    }

    private fun button(label: String, hierarchy: ButtonHierarchy, size: ButtonSize = ButtonSize.MD, onTap: () -> Unit): Button =
        Button(activity).apply {
            text = label
            contentDescription = label
            GalaxyStyles.button(this, hierarchy, size)
            setOnClickListener { onTap() }
        }

    private fun dp(v: Int) = (v * activity.resources.displayMetrics.density).toInt()

    private fun lp(top: Int = 0) =
        LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(top)
        }

    private fun hex(bytes: ByteArray): String {
        val chars = CharArray(bytes.size * 2)
        val digits = "0123456789abcdef"
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            chars[i * 2] = digits[v ushr 4]
            chars[i * 2 + 1] = digits[v and 0x0F]
        }
        return String(chars)
    }

    companion object {
        private const val STATE_SAVE_PICKER_PENDING = "appshare.fileTransfer.savePickerPending"
    }
}
