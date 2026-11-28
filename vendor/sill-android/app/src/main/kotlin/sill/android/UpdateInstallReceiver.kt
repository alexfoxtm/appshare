package sill.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.widget.Toast

/** Keep the system's consent request until AppShare is foreground and can present it. Main thread. */
class UpdateInstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        if (id < 0 || (id != active && id != savedSession(context))) return
        active = id
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                confirmation = confirm
                if (confirm == null) {
                    finish(context, id)
                    Toast.makeText(context, "Android did not provide update confirmation.", Toast.LENGTH_LONG).show()
                } else present()
            }
            PackageInstaller.STATUS_SUCCESS -> finish(context, id)
            else -> {
                finish(context, id)
                Toast.makeText(context, "AppShare update was not installed.", Toast.LENGTH_LONG).show()
            }
        }
    }

    companion object {
        private var active: Int? = null
        private var confirmation: Intent? = null
        private var presenter: ((Intent) -> Boolean)? = null
        val installing: Boolean get() = active != null

        private const val SESSION_ID = "sessionId"

        private fun preferences(context: Context) =
            context.getSharedPreferences("appshare-update-install", Context.MODE_PRIVATE)

        private fun savedSession(context: Context): Int = preferences(context).getInt(SESSION_ID, -1)

        fun begin(context: Context, id: Int): Boolean {
            if (installing || savedSession(context) >= 0) return false
            if (!preferences(context).edit().putInt(SESSION_ID, id).commit()) return false
            active = id
            return true
        }

        fun finish(context: Context, id: Int) {
            if (id != active) return
            active = null
            confirmation = null
            if (savedSession(context) == id) preferences(context).edit().remove(SESSION_ID).commit()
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
            preferences(context).edit().remove(SESSION_ID).commit()
            return pending
        }

        fun attach(next: (Intent) -> Boolean) {
            presenter = next
            present()
        }

        fun detach(previous: (Intent) -> Boolean) {
            if (presenter === previous) presenter = null
        }

        private fun present() {
            val intent = confirmation ?: return
            if (presenter?.invoke(intent) == true) confirmation = null
        }
    }
}
