package sill.android

import android.system.ErrnoException
import android.system.OsConstants
import java.util.concurrent.atomic.AtomicReference

/**
 * Tracks ownership of AppShare's `ACTION_CREATE_DOCUMENT` save picker and guards copy lifecycle /
 * late-commit races so cleanup stays tied to the destination returned by this picker launch.
 */
internal class FileSaveGuard<T : Any>(restoredPickerPending: Boolean = false) {
    enum class CopyState {
        RUNNING,
        COPY_DONE,
        COMMITTED,
        CANCELLED,
    }

    enum class CopyOutcome(val reason: String? = null, val sentence: String? = null) {
        SUCCESS,
        CANT_SAVE("cantSave", "Couldn’t save in that folder. Choose one you can write to, such as Downloads."),
        NO_ROOM("noRoom", "That folder doesn’t have enough free space. Free some space, or choose another."),
        CANCELLED;

        companion object {
            fun fromException(error: Exception): CopyOutcome {
                val noRoom = generateSequence<Throwable>(error) { it.cause }.any {
                    it is ErrnoException && (it.errno == OsConstants.ENOSPC || it.errno == OsConstants.EDQUOT)
                }
                return if (noRoom) NO_ROOM else CANT_SAVE
            }
        }
    }

    class ActiveCopy<T : Any>(
        val transferId: String,
        val uri: T,
    ) {
        internal val state = AtomicReference(CopyState.RUNNING)
        // Read and written only on the copy worker, after opening the truncating stream.
        internal var destinationOpened = false

        val isRunning: Boolean
            get() = state.get() == CopyState.RUNNING
    }

    var pickerPending: Boolean = restoredPickerPending
        private set

    private var activeCopy: ActiveCopy<T>? = null

    val hasActiveCopy: Boolean
        get() = activeCopy != null

    fun onPickerLaunched() {
        pickerPending = true
    }

    fun onPickerLaunchFailed() {
        pickerPending = false
    }

    /** Consumes and returns whether the incoming Activity result belongs to our launched picker. */
    fun consumePickerResult(): Boolean {
        val owned = pickerPending
        pickerPending = false
        return owned
    }

    fun beginCopy(transferId: String, uri: T): Pair<ActiveCopy<T>, T?> {
        val supersededToDelete = cancelActiveCopy()
        val copy = ActiveCopy(transferId, uri)
        activeCopy = copy
        return copy to supersededToDelete
    }

    /** Called on the I/O worker after closing the output stream cleanly. False means cancelled in flight. */
    fun markCopyFinishedOnWorker(copy: ActiveCopy<T>): Boolean =
        copy.state.compareAndSet(CopyState.RUNNING, CopyState.COPY_DONE)

    /** Called on the I/O worker before deleting the failed or cancelled destination document. */
    fun markCopyFailedOnWorker(copy: ActiveCopy<T>) {
        copy.state.set(CopyState.CANCELLED)
    }

    /** Called on the main thread to finalize a clean copy; rejects late commits after cancel/revoke/destroy. */
    fun commitOnMain(copy: ActiveCopy<T>): Boolean {
        if (activeCopy !== copy) return false
        if (!copy.state.compareAndSet(CopyState.COPY_DONE, CopyState.COMMITTED)) return false
        activeCopy = null
        return true
    }

    /** Clears the active copy reference on main after worker-side failure/cancel handling. */
    fun finishFailedOnMain(copy: ActiveCopy<T>): Boolean {
        if (activeCopy !== copy) return false
        activeCopy = null
        return true
    }

    /**
     * Cancels any in-flight save copy.
     *
     * Returns the picker-created URI to delete off the UI thread ONLY when the worker already closed
     * the stream (`COPY_DONE`) before main committed. When the copy is still `RUNNING`, the worker
     * observes `CANCELLED`, closes the stream, and deletes the document itself. Committed copies are
     * never returned for deletion.
     */
    fun cancelActiveCopy(): T? {
        val copy = activeCopy ?: return null
        activeCopy = null
        val prev = copy.state.getAndSet(CopyState.CANCELLED)
        return if (prev == CopyState.COPY_DONE) copy.uri else null
    }
}
