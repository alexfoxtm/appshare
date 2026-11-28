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
        if (id != active) return
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                confirmation = confirm
                if (confirm == null) {
                    finish(id)
                    Toast.makeText(context, "Android did not provide update confirmation.", Toast.LENGTH_LONG).show()
                } else present()
            }
            PackageInstaller.STATUS_SUCCESS -> finish(id)
            else -> {
                finish(id)
                Toast.makeText(context, "AppShare update was not installed.", Toast.LENGTH_LONG).show()
            }
        }
    }

    companion object {
        private var active: Int? = null
        private var confirmation: Intent? = null
        private var presenter: ((Intent) -> Boolean)? = null
        val installing: Boolean get() = active != null

        fun begin(id: Int): Boolean {
            if (installing) return false
            active = id
            return true
        }

        fun finish(id: Int) {
            if (id != active) return
            active = null
            confirmation = null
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
