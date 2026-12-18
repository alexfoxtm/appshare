package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.SystemClock
import android.provider.DocumentsContract
import android.text.format.Formatter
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
    private val tell: (String) -> AlertDialog?,
    private val acceptsUpdate: (Session, FileTransfer.Offer) -> Boolean = { _, _ -> false },
    private val receivedUpdate: (Session, FileTransfer.Offer, File) -> Boolean = { _, _, _ -> false },
    private val updateOwns: (String) -> Boolean = { false },
    private val updateVersion: (String) -> String?,
    private val onProgressChanged: () -> Unit,
    private val dialogPane: () -> android.graphics.Rect?,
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

    private val restoredPickerPending =
        savedInstanceState?.getBoolean(STATE_SAVE_PICKER_PENDING, false) == true
    private val restoredFileName = savedInstanceState?.getString(STATE_SAVE_FILE_NAME)
    private val restoredUnsavedFile =
        savedInstanceState?.getBoolean(STATE_SAVE_UNSAVED_FILE, false) == true ||
            restoredPickerPending || restoredFileName != null
    private var saveLostAfterRecreation = restoredUnsavedFile
    private val state = FileReceiveSession()
    private val saveGuard = FileSaveGuard<Uri>(
        restoredPickerPending = restoredPickerPending,
    )
    private val stagingDir = File(activity.cacheDir, "file-transfer-staging")
    private val io = Executors.newSingleThreadExecutor { r ->
        Thread(r, "appshare-file-rx").apply { isDaemon = true }
    }

    private var boundSession: Session? = null
    private var transferSession: Session? = null
    private var transferEnded = false
    private var stagedFile: File? = null
    private var activeWriter: StagingWriter? = null

    private var offerDialog: AlertDialog? = null
    var progressBanner: GalaxyTransferBanner? = null
        private set
    private var savePromptDialog: AlertDialog? = null
    private var saveFailureDialog: AlertDialog? = null
    private var savingDialog: AlertDialog? = null
    private var timeoutTick: Runnable? = null

    init {
        if (restoredUnsavedFile) {
            // Keep the verified staging file across recreation. When the picker was open, report
            // the lost save with its result; when File ready was showing, there is no result to wait for.
            if (restoredPickerPending) {
                // onSavePickerResult reports the loss when the picker returns.
            } else {
                saveLostAfterRecreation = false
                main.post {
                    if (!activity.isFinishing && !activity.isDestroyed) {
                        tell(unsavedAfterRecreationMessage())
                    }
                }
            }
        } else {
            io.execute { wipeStagingDirectory() }
        }
    }

    fun onSaveInstanceState(outState: Bundle) {
        if (saveGuard.pickerPending) {
            outState.putBoolean(STATE_SAVE_PICKER_PENDING, true)
        }
        val offer = when (val phase = state.phase) {
            is FileReceiveSession.Phase.Verified -> phase.offer
            is FileReceiveSession.Phase.Saving -> phase.offer
            else -> null
        }
        if (offer != null) {
            outState.putBoolean(STATE_SAVE_UNSAVED_FILE, true)
            outState.putString(STATE_SAVE_FILE_NAME, offer.name)
        } else if (saveLostAfterRecreation) {
            outState.putBoolean(STATE_SAVE_UNSAVED_FILE, true)
            restoredFileName?.let { outState.putString(STATE_SAVE_FILE_NAME, it) }
        }
    }

    fun onSessionChanged(next: Session?, revoked: Boolean) {
        boundSession = next
        val owner = transferSession
        if (next == null && state.phase !is FileReceiveSession.Phase.Idle) {
            // A ready or saving file belongs to the session that is now gone; it must not
            // reopen File ready after a plain disconnect.
            transferEnded = true
        }
        if (owner != null && owner !== next) {
            transferEnded = true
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
        // The session is gone: a pending failure message belongs to it. Close the message with
        // its listener detached so it cannot reopen File ready for the ended session.
        if (next == null) dismissSaveFailureDialog()
    }

    fun onResume() {
        val verified = state.phase as? FileReceiveSession.Phase.Verified ?: return
        if (updateOwns(verified.offer.id)) return
        if (isForeground() && !activity.isFinishing && !activity.isDestroyed &&
            savePromptDialog?.isShowing != true && saveFailureDialog?.isShowing != true &&
            sessionConnected()
        ) {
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
            if (saveLostAfterRecreation) {
                saveLostAfterRecreation = false
                if (!activity.isFinishing && !activity.isDestroyed) {
                    tell(unsavedAfterRecreationMessage())
                }
            }
            return
        }
        val offer = current.offer
        if (resultCode != Activity.RESULT_OK || uri == null) {
            // Picker cancelled: return Saving → Verified and offer Save… / Discard without retransfer.
            if (file != null && file.exists() && state.cancelSaving(offer.id)) {
                if (isForeground() && !activity.isFinishing && !activity.isDestroyed) {
                    showSavePromptDialog(offer)
                }
            } else {
                state.finishSaving(offer.id)
                discardStaging()
                transferSession = null
            }
            return
        }
        if (!ownedPickerResult || !isOwnedDocumentUri(uri)) {
            if (file != null && file.exists() && state.cancelSaving(offer.id)) {
                if (isForeground() && !activity.isFinishing && !activity.isDestroyed) {
                    showSavePromptDialog(offer)
                }
            } else {
                state.finishSaving(offer.id)
                discardStaging()
                transferSession = null
            }
            return
        }
        if (file == null || !file.exists()) {
            state.finishSaving(offer.id)
            discardStaging()
            transferSession = null
            deleteFailedDestinationAsync(uri)
            if (!activity.isFinishing && !activity.isDestroyed) {
                tell("Couldn’t save ${offer.name}.")
            }
            return
        }
        val (copy, supersededUri) = saveGuard.beginCopy(offer.id, uri)
        if (supersededUri != null) deleteFailedDestinationAsync(supersededUri, destinationOpened = true)
        showSavingDialog(offer.name)
        io.execute {
            activeWriter?.closeQuietly()
            activeWriter = null
            var outcome = copyStagedFile(file, uri, copy)
            if (outcome == FileSaveGuard.CopyOutcome.SUCCESS) {
                if (!saveGuard.markCopyFinishedOnWorker(copy)) {
                    outcome = FileSaveGuard.CopyOutcome.CANCELLED
                }
            }
            if (outcome != FileSaveGuard.CopyOutcome.SUCCESS) {
                saveGuard.markCopyFailedOnWorker(copy)
                deleteFailedDestination(uri, destinationOpened = copy.destinationOpened)
            }
            // A refused or failed copy keeps the verified file for Save… at another location.
            if (!outcome.keepsVerifiedFile) file.delete()
            main.post {
                when (outcome) {
                    FileSaveGuard.CopyOutcome.SUCCESS -> {
                        if (!saveGuard.commitOnMain(copy)) return@post
                    }
                    FileSaveGuard.CopyOutcome.CANCELLED -> {
                        saveGuard.finishFailedOnMain(copy)
                        return@post
                    }
                    FileSaveGuard.CopyOutcome.PROVIDER_REFUSED,
                    FileSaveGuard.CopyOutcome.IO_ERROR -> {
                        if (!saveGuard.finishFailedOnMain(copy)) return@post
                    }
                }
                dismissSavingDialog()
                val failureMessage = when (outcome) {
                    FileSaveGuard.CopyOutcome.PROVIDER_REFUSED ->
                        "The chosen location didn’t allow saving ${offer.name}."
                    FileSaveGuard.CopyOutcome.IO_ERROR -> "Couldn’t save ${offer.name}."
                    else -> null
                }
                if (outcome.keepsVerifiedFile && state.failSaving(offer.id)) {
                    // Back to File ready: Save… retries another location, Discard deletes the file.
                    // The message is its own dialog, so File ready waits until it is dismissed.
                    if (!activity.isFinishing && !activity.isDestroyed) {
                        if (failureMessage != null) showSaveFailureThenPrompt(offer, failureMessage)
                        else if (isForeground()) showSavePromptDialog(offer)
                    }
                    return@post
                }
                state.finishSaving(offer.id)
                if (outcome.keepsVerifiedFile) discardStaging() else if (stagedFile == file) stagedFile = null
                transferSession = null
                if (!activity.isFinishing && !activity.isDestroyed) {
                    when (outcome) {
                        FileSaveGuard.CopyOutcome.SUCCESS ->
                            Toast.makeText(activity, "Saved ${offer.name}", Toast.LENGTH_SHORT).show()
                        FileSaveGuard.CopyOutcome.PROVIDER_REFUSED,
                        FileSaveGuard.CopyOutcome.IO_ERROR -> failureMessage?.let(tell)
                        FileSaveGuard.CopyOutcome.CANCELLED -> Unit
                    }
                }
            }
        }
    }

    fun shutdown() {
        // Keep the verified file across any destroy while it is waiting to be saved or when a
        // recreated host still has to report the lost save, not only configuration changes.
        val keepStaging = state.phase is FileReceiveSession.Phase.Verified ||
            state.phase is FileReceiveSession.Phase.Saving ||
            saveLostAfterRecreation
        cancelTimeout()
        dismissAllDialogs()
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
                if (!keepStaging) wipeStagingDirectory()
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
            transferEnded = false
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
            if (!activity.isFinishing && !activity.isDestroyed) tell("File transfer stopped.")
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
                        tell("Couldn’t receive the file due to a storage error.")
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
                        tell("The received file couldn’t be verified.")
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
                Toast.makeText(activity, msg, Toast.LENGTH_SHORT).show()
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
                                tell("Couldn’t prepare temporary storage for the file.")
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
                                tell("Couldn’t prepare temporary storage for the file.")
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
        dismissSaveFailureDialog()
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
            state.finishSaving(offer.id)
            discardStaging()
            transferSession = null
            tell("No file picker is available on this device.")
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
        } catch (_: SecurityException) {
            return FileSaveGuard.CopyOutcome.PROVIDER_REFUSED
        } catch (_: UnsupportedOperationException) {
            return FileSaveGuard.CopyOutcome.PROVIDER_REFUSED
        } catch (_: Exception) {
            return FileSaveGuard.CopyOutcome.IO_ERROR
        } ?: return FileSaveGuard.CopyOutcome.PROVIDER_REFUSED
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
        } catch (_: SecurityException) {
            FileSaveGuard.CopyOutcome.PROVIDER_REFUSED
        } catch (_: UnsupportedOperationException) {
            FileSaveGuard.CopyOutcome.PROVIDER_REFUSED
        } catch (_: Exception) {
            if (!copy.isRunning) FileSaveGuard.CopyOutcome.CANCELLED
            else FileSaveGuard.CopyOutcome.IO_ERROR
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

    private fun showOfferDialog(offer: FileTransfer.Offer) {
        dismissOfferDialog()
        if (activity.isFinishing || activity.isDestroyed) return
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, pad)
        }
        val nameView = TextView(activity).apply {
            DiscoveryStyle.styleBody(this)
            text = offer.name
        }
        val detailView = TextView(activity).apply {
            DiscoveryStyle.styleMuted(this)
            val sizeText = Formatter.formatShortFileSize(activity, offer.size)
            text = "$sizeText · You’ll choose where to save it after it finishes downloading."
        }
        box.addView(nameView)
        box.addView(detailView, lp(top = DesignTokens.Layout.LINE_GAP_DP))
        val accept = button("Accept", primary = true) { acceptOffer(offer) }
        val decline = button("Decline", primary = false) { declineOffer(offer.id) }
        box.addView(accept, lp(top = DesignTokens.Space.MD_DP))
        box.addView(decline, lp(top = DesignTokens.Space.XS_DP))

        val dialog = AlertDialog.Builder(activity)
            .setTitle("Receive file from ${macName()}?")
            .setView(ScrollView(activity).apply { addView(box) })
            .setOnCancelListener { declineOffer(offer.id) }
            .create()
        offerDialog = dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = activity.window.decorView, workspace = dialogPane)
    }

    private fun showProgressBanner(offer: FileTransfer.Offer) {
        dismissProgressBanner()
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
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, pad)
        }
        val nameView = TextView(activity).apply {
            DiscoveryStyle.styleBody(this)
            text = "${offer.name} is ready to save."
        }
        val save = button("Save…", primary = true) {
            dismissSavePromptDialog()
            launchSavePickerOrPrompt(offer)
        }
        val discard = button("Discard", primary = false) { cancelActiveByUser() }
        box.addView(nameView)
        box.addView(save, lp(top = DesignTokens.Space.MD_DP))
        box.addView(discard, lp(top = DesignTokens.Space.XS_DP))

        val dialog = AlertDialog.Builder(activity)
            .setTitle("File ready")
            .setView(ScrollView(activity).apply { addView(box) })
            .setCancelable(false)
            .create()
        dialog.setCanceledOnTouchOutside(false)
        savePromptDialog = dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = activity.window.decorView, workspace = dialogPane)
    }

    private fun showSavingDialog(name: String) {
        dismissSavingDialog()
        if (activity.isFinishing || activity.isDestroyed) return
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, pad)
        }
        val bar = ProgressBar(activity).apply { isIndeterminate = true }
        val label = TextView(activity).apply {
            DiscoveryStyle.styleMuted(this)
            text = "Saving $name…"
        }
        box.addView(bar)
        box.addView(label, lp(top = DesignTokens.Space.SM_DP))
        val dialog = AlertDialog.Builder(activity)
            .setTitle("Saving file")
            .setView(ScrollView(activity).apply { addView(box) })
            .setCancelable(false)
            .create()
        savingDialog = dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = activity.window.decorView, workspace = dialogPane)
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
                        Toast.makeText(activity, "File transfer timed out.", Toast.LENGTH_SHORT).show()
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

    private fun showSaveFailureThenPrompt(offer: FileTransfer.Offer, message: String) {
        val dialog = tell(message) ?: run {
            if (isForeground()) showSavePromptDialog(offer)
            return
        }
        saveFailureDialog = dialog
        dialog.setOnDismissListener {
            if (saveFailureDialog === dialog) saveFailureDialog = null
            if (sessionConnected() && isForeground() && !activity.isFinishing && !activity.isDestroyed) {
                showSavePromptDialog(offer)
            }
        }
    }

    /** Whether the transfer that owns the ready file still has a live bound session. */
    private fun sessionConnected(): Boolean {
        if (transferEnded) return false
        val owner = transferSession ?: return true
        return boundSession === owner && !owner.isEnded
    }

    private fun dismissSaveFailureDialog() {
        val d = saveFailureDialog
        saveFailureDialog = null
        d?.setOnDismissListener(null)
        d?.dismiss()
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
        dismissSaveFailureDialog()
        dismissSavePromptDialog()
        dismissSavingDialog()
    }

    private fun button(label: String, primary: Boolean, onTap: () -> Unit): Button =
        Button(activity).apply {
            text = label
            contentDescription = label
            isAllCaps = false
            GalaxyChrome.action(this, if (primary) GalaxyChrome.Tone.FILLED else GalaxyChrome.Tone.TEXT)
            setOnClickListener { onTap() }
        }

    private fun dp(v: Int) = (v * activity.resources.displayMetrics.density).toInt()

    private fun lp(top: Int = 0) =
        LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(top)
        }

    private fun unsavedAfterRecreationMessage(): String {
        val subject = restoredFileName?.takeIf { it.isNotBlank() } ?: "The file"
        return "$subject wasn’t saved and needs to be sent again from ${macName()}."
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
        private const val STATE_SAVE_UNSAVED_FILE = "appshare.fileTransfer.unsavedFile"
        private const val STATE_SAVE_FILE_NAME = "appshare.fileTransfer.saveFileName"
    }
}
