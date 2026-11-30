package sill.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.SystemClock
import android.util.Log
import android.widget.Toast

/** Keep the system's consent request until AppShare is foreground and can present it. Main thread. */
class UpdateInstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        if (id < 0 || (id != active && id != savedSession(context))) return
        if (active != id) {
            val saved = preferences(context)
            submittedAt = saved.getLong(SUBMITTED_AT, -1).takeIf { it >= 0 }
            confirmationPresentedAt = saved.getLong(CONFIRMATION_PRESENTED_AT, -1).takeIf { it >= 0 }
        }
        active = id
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                confirmation = confirm
                if (confirm == null) {
                    finish(context, id)
                    Toast.makeText(context, "Android did not provide update confirmation.", Toast.LENGTH_LONG).show()
                } else present(context)
            }
            PackageInstaller.STATUS_SUCCESS -> {
                logResult("success")
                finish(context, id)
            }
            else -> {
                logResult("failure")
                finish(context, id)
                Toast.makeText(context, "AppShare update was not installed.", Toast.LENGTH_LONG).show()
            }
        }
    }

    companion object {
        private var active: Int? = null
        private var confirmation: Intent? = null
        private var presenter: ((Intent) -> Boolean)? = null
        private var submittedAt: Long? = null
        private var confirmationPresentedAt: Long? = null
        val installing: Boolean get() = active != null

        private const val SESSION_ID = "sessionId"
        private const val SUBMITTED_AT = "submittedAtElapsed"
        private const val CONFIRMATION_PRESENTED_AT = "confirmationPresentedAtElapsed"

        private fun preferences(context: Context) =
            context.getSharedPreferences("appshare-update-install", Context.MODE_PRIVATE)

        private fun savedSession(context: Context): Int = preferences(context).getInt(SESSION_ID, -1)

        fun begin(context: Context, id: Int): Boolean {
            if (installing || savedSession(context) >= 0) return false
            val started = SystemClock.elapsedRealtime()
            if (!preferences(context).edit().putInt(SESSION_ID, id).putLong(SUBMITTED_AT, started)
                    .remove(CONFIRMATION_PRESENTED_AT).commit()) return false
            active = id
            submittedAt = started
            confirmationPresentedAt = null
            return true
        }

        fun finish(context: Context, id: Int) {
            if (id != active) return
            active = null
            confirmation = null
            submittedAt = null
            confirmationPresentedAt = null
            if (savedSession(context) == id) clearSavedSession(context)
        }

        /** A dead process cannot recover a consent Intent already delivered to it. Discard that
         * exact pending installer session. A new download can then create a fresh one. */
        fun recoverInterrupted(context: Context): Boolean {
            if (installing) return false
            val id = savedSession(context)
            if (id < 0) return false
            val installer = context.packageManager.packageInstaller
            val pending = installer.getSessionInfo(id) != null
            if (pending) try { installer.abandonSession(id) } catch (_: Exception) {}
            clearSavedSession(context)
            return pending
        }

        private fun clearSavedSession(context: Context) {
            preferences(context).edit().remove(SESSION_ID).remove(SUBMITTED_AT)
                .remove(CONFIRMATION_PRESENTED_AT).commit()
        }

        fun attach(context: Context, next: (Intent) -> Boolean) {
            presenter = next
            present(context)
        }

        fun detach(previous: (Intent) -> Boolean) {
            if (presenter === previous) presenter = null
        }

        // Android reports confirmation presentation and the final result. The combined interval
        // includes the user's response time. The submission time survives process replacement.
        private fun logResult(outcome: String) {
            val now = SystemClock.elapsedRealtime()
            val total = submittedAt?.takeIf { it <= now }?.let { " elapsed_ms=${now - it}" }.orEmpty()
            val confirmation = confirmationPresentedAt?.takeIf { it <= now }
                ?.let { " confirmation_and_install_ms=${now - it}" }.orEmpty()
            Log.i("AppShareUpdate", "installer_result outcome=$outcome$total$confirmation")
        }

        private fun present(context: Context) {
            val intent = confirmation ?: return
            if (presenter?.invoke(intent) == true) {
                val now = SystemClock.elapsedRealtime()
                confirmationPresentedAt = now
                if (active == savedSession(context)) {
                    preferences(context).edit().putLong(CONFIRMATION_PRESENTED_AT, now).apply()
                }
                val elapsed = submittedAt?.let { " elapsed_ms=${now - it}" }.orEmpty()
                Log.i("AppShareUpdate", "installer_confirmation_presented$elapsed")
                confirmation = null
            }
        }
    }
}
