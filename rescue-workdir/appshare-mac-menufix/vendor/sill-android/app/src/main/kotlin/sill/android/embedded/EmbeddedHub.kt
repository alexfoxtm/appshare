package sill.android.embedded

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.Build
import android.util.AtomicFile
import sill.protocol.AccountSnapshot
import sill.protocol.EmbeddedController
import sill.protocol.NetBridge
import sill.protocol.NetDir
import sill.protocol.NodeLinks
import sill.protocol.OfficialLogin
import sill.protocol.ProcessOwner
import java.io.File

/**
 * The one embedded node for this process. Activities attach and detach; configuration changes
 * do not construct another [NativeInterfaces] or log the account out.
 */
class EmbeddedHub private constructor(context: Context) {
    private val application = context.applicationContext
    private val links = NativeInterfaces(application)
    private val owner = ProcessOwner()
    private val main = Handler(Looper.getMainLooper())
    private val stateDir = File(application.noBackupFilesDir, "appshare-net")
    private val consent = AtomicFile(File(application.noBackupFilesDir, "appshare-network-enabled"))
    private val statusListener = java.util.concurrent.atomic.AtomicReference<((AccountSnapshot) -> Unit)?>(null)
    private val loginListener = java.util.concurrent.atomic.AtomicReference<((String) -> Unit)?>(null)

    val controller: EmbeddedController = EmbeddedController(
        prepare = { NetDir.prepare(application.noBackupFilesDir); NativeNode.load() },
        transport = { request -> NativeNode.call(request) },
        links = object : NodeLinks {
            override fun start(): Boolean = links.start()
            override fun stop() = links.stop()
        },
        accountEnabled = {
            try { consent.readFully().contentEquals(byteArrayOf(1)) } catch (_: java.io.IOException) { false }
        },
        saveAccountEnabled = { enabled ->
            if (enabled) {
                val out = consent.startWrite()
                try {
                    out.write(1)
                    consent.finishWrite(out)
                } catch (e: java.io.IOException) {
                    consent.failWrite(out)
                    throw e
                }
            } else {
                consent.delete()
                if (consent.baseFile.exists()) throw java.io.IOException("could not clear network consent")
            }
        },
        displayName = Build.MODEL,
    )

    @Volatile private var attached: Any? = null

    init {
        controller.onStatus = onStatus@{ snap ->
            val who = attached
            val callback = statusListener.get() ?: return@onStatus
            if (who == null) return@onStatus
            main.post { if (owner.isCurrent(who) && controller.isCurrentSnapshot(snap)) callback(snap) }
        }
        controller.onLoginUrl = onLoginUrl@{ url, attempt ->
            if (!OfficialLogin.allows(url)) return@onLoginUrl
            val who = attached
            val callback = loginListener.get() ?: return@onLoginUrl
            if (who == null) return@onLoginUrl
            main.post { if (owner.isCurrent(who) && controller.isCurrentLogin(attempt)) callback(url) }
        }
    }

    fun attach(who: Any, onStatus: (AccountSnapshot) -> Unit, onLogin: (String) -> Unit) {
        owner.attach(who)
        attached = who
        statusListener.set(onStatus)
        loginListener.set(onLogin)
    }

    fun detach(who: Any) {
        owner.detach(who)
        if (attached === who) {
            attached = null
            statusListener.set(null)
            loginListener.set(null)
        }
    }

    fun isAccountEnabled(): Boolean =
        try { consent.readFully().contentEquals(byteArrayOf(1)) } catch (_: java.io.IOException) { false }

    fun foreground() {
        controller.foreground(stateDir.absolutePath)
    }

    fun background() = controller.background()

    fun logout() = controller.logout()

    fun pollNow() = controller.pollNow()

    fun requestLogin() = controller.requestLogin()

    fun browserReturned() = controller.browserReturned()

    /** Null on the main thread. One bridge, held until [release]. */
    fun dial(peerId: String): NetBridge? {
        if (Looper.myLooper() == Looper.getMainLooper()) return null
        return controller.dial(peerId)
    }

    fun release(handle: String) = controller.release(handle)

    companion object {
        @Volatile private var instance: EmbeddedHub? = null

        fun get(context: Context): EmbeddedHub {
            instance?.let { return it }
            return synchronized(this) {
                instance ?: EmbeddedHub(context.applicationContext).also { instance = it }
            }
        }
    }
}
