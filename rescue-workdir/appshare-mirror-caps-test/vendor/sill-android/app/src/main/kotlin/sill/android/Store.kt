package sill.android

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.provider.Settings
import android.util.Base64
import sill.protocol.DeviceIdentity
import sill.protocol.B64u
import sill.protocol.Json
import sill.protocol.PairedMac
import sill.protocol.RecentSharedApp
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.spec.ECGenParameterSpec
import java.util.UUID

/**
 * What this device keeps: its own key (made once in Android Keystore, which never lets it out; the
 * Macs it paired with pin it) and the Macs it paired with (app-private storage, no backups).
 */
class Store(context: Context) {
    private val app = context.applicationContext
    private val prefs = app.getSharedPreferences("sill", Context.MODE_PRIVATE)

    val identity: DeviceIdentity by lazy { loadIdentity() }

    @Synchronized
    private fun loadIdentity(): DeviceIdentity {
        // Android Keystore first: the key is made there and never leaves it.
        try {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            if (!ks.containsAlias(KEY_ALIAS) && prefs.getString("deviceKey", null) == null) {
                val g = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
                g.initialize(KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
                    .build())
                g.generateKeyPair()
            }
            if (ks.containsAlias(KEY_ALIAS)) {
                val priv = ks.getKey(KEY_ALIAS, null) as PrivateKey
                val pub = ks.getCertificate(KEY_ALIAS).publicKey
                return DeviceIdentity.fromKeys(priv, pub)
            }
        } catch (e: Exception) {
            android.util.Log.w("SillStore", "Keystore unavailable, using app storage: $e")
        }
        val priv = prefs.getString("deviceKey", null)
        val pub = prefs.getString("devicePublicKey", null)
        if (priv != null && pub != null) {
            try {
                return DeviceIdentity.load(Base64.decode(priv, Base64.NO_WRAP), Base64.decode(pub, Base64.NO_WRAP))
            } catch (_: Exception) {
                // Unreadable: make a new one (every Mac will ask to pair again).
            }
        }
        val id = DeviceIdentity.generate()
        prefs.edit()
            .putString("deviceKey", Base64.encodeToString(id.privateKeyBytes(), Base64.NO_WRAP))
            .putString("devicePublicKey", Base64.encodeToString(id.publicKeyBytes(), Base64.NO_WRAP))
            .apply()
        return id
    }

    /** The name a Mac shows for this device (its Devices list, its log). */
    val deviceName: String
        get() = prefs.getString("deviceName", null)
            ?: Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() }
            ?: Build.MODEL

    val model: String get() = "${Build.MANUFACTURER} ${Build.MODEL}".take(64)

    @Synchronized
    fun pairedMacs(): List<PairedMac> {
        val text = prefs.getString("pairedMacs", null) ?: return emptyList()
        val list = try { Json.parse(text) as? List<*> } catch (_: Exception) { null } ?: return emptyList()
        return list.mapNotNull { e ->
            @Suppress("UNCHECKED_CAST")
            (e as? Map<String, Any?>)?.let { PairedMac.fromJson(it) }
        }
    }

    @Synchronized
    fun save(mac: PairedMac, verifiedNode: Boolean = false, newPairing: Boolean = false) {
        val edit = prefs.edit()
        if (newPairing) edit.remove(terminalKey(mac.macID)).remove(favoriteKey(mac.macID))
        write(PairedMac.upsert(pairedMacs(), mac, verifiedNode), edit)
    }

    @Synchronized
    fun forget(macID: String) {
        val edit = prefs.edit().remove("lastSharedApp.$macID").remove(terminalKey(macID)).remove(favoriteKey(macID))
        write(pairedMacs().filter { it.macID != macID }, edit)
    }

    @Synchronized
    fun forgetAll() {
        val edit = prefs.edit()
        prefs.all.keys.filter { it.startsWith("lastSharedApp.") || it.startsWith("terminalSession.") || it.startsWith("favoriteApps.") }
            .forEach { edit.remove(it) }
        write(emptyList(), edit)
    }

    private fun terminalKey(macID: String) = "terminalSession.$macID"

    @Synchronized
    fun terminalSession(mac: PairedMac, visibleOnly: Boolean = false): UUID? {
        val text = prefs.getString(terminalKey(mac.macID), null) ?: return null
        val prefix = "${B64u.encode(mac.fingerprint)}:"
        if (!text.startsWith(prefix) || (visibleOnly && !text.endsWith(":visible"))) return null
        val token = text.removePrefix(prefix).removeSuffix(":visible")
        return try { UUID.fromString(token).takeIf { it.toString() == token } }
        catch (_: IllegalArgumentException) { null }
    }

    @Synchronized
    fun saveTerminalSession(mac: PairedMac, session: UUID, visible: Boolean): Boolean {
        if (pairedMacs().none { it.macID == mac.macID && it.fingerprint.contentEquals(mac.fingerprint) }) return false
        // Commit before sending Start, so killing the process immediately after cannot lose the ID.
        val visibility = if (visible) ":visible" else ""
        return prefs.edit().putString(terminalKey(mac.macID), "${B64u.encode(mac.fingerprint)}:$session$visibility").commit()
    }

    @Synchronized
    fun hideTerminalSession(mac: PairedMac) {
        val id = terminalSession(mac, visibleOnly = true) ?: return
        saveTerminalSession(mac, id, visible = false)
    }

    @Synchronized
    fun clearTerminalSession(mac: PairedMac, session: UUID): Boolean {
        return terminalSession(mac) == session && prefs.edit().remove(terminalKey(mac.macID)).commit()
    }

    @Synchronized
    fun lastSharedApp(macID: String): String? =
        pairedMacs().takeIf { list -> list.any { it.macID == macID } }
            ?.let { prefs.getString("lastSharedApp.$macID", null)?.takeIf(RecentSharedApp::validBundleID) }

    @Synchronized
    fun rememberSharedApp(macID: String, bundleID: String) {
        if (!RecentSharedApp.validBundleID(bundleID) || pairedMacs().none { it.macID == macID }) return
        if (lastSharedApp(macID) != bundleID) prefs.edit().putString("lastSharedApp.$macID", bundleID).apply()
    }

    private fun favoriteKey(macID: String) = "favoriteApps.$macID"

    @Synchronized
    fun favoriteApps(macID: String): Set<String> {
        if (pairedMacs().none { it.macID == macID && it.fingerprint.size == 32 }) return emptySet()
        return prefs.getStringSet(favoriteKey(macID), emptySet()).orEmpty()
            .filter(RecentSharedApp::validBundleID).take(12).toSet()
    }

    @Synchronized
    fun toggleFavoriteApp(macID: String, bundleID: String) {
        if (!RecentSharedApp.validBundleID(bundleID) ||
            pairedMacs().none { it.macID == macID && it.fingerprint.size == 32 }) return
        val selected = favoriteApps(macID)
        val updated = if (bundleID in selected) selected - bundleID else {
            if (selected.size >= 12) return
            selected + bundleID
        }
        prefs.edit().putStringSet(favoriteKey(macID), updated).apply()
    }

    companion object {
        private const val KEY_ALIAS = "dev.appshare.android.device-key"
        internal const val MIN_TOUCH_SCROLL_QUARTERS = 2
        internal const val DEFAULT_TOUCH_SCROLL_QUARTERS = 4
        internal const val MAX_TOUCH_SCROLL_QUARTERS = 32
        private val touchScrollRange = MIN_TOUCH_SCROLL_QUARTERS..MAX_TOUCH_SCROLL_QUARTERS
    }

    private fun write(list: List<PairedMac>, edit: SharedPreferences.Editor) {
        edit.putString("pairedMacs", Json.write(list.map { it.toJson() })).apply()
    }

    /** Addresses typed in "Connect by address", newest first. */
    fun recentAddresses(): List<String> =
        prefs.getString("recentAddresses", null)?.split('\n')?.filter { it.isNotBlank() } ?: emptyList()

    fun rememberAddress(a: String) {
        val list = (listOf(a) + recentAddresses().filter { it != a }).take(5)
        prefs.edit().putString("recentAddresses", list.joinToString("\n")).apply()
    }

    /** Mac shortcuts: physical Ctrl is sent as ⌘. Off, the default, keeps Ctrl for a terminal. */
    var macShortcuts: Boolean
        get() = prefs.getBoolean("macShortcuts", false)
        set(v) { prefs.edit().putBoolean("macShortcuts", v).apply() }

    /** Share Clipboard. Off until the person turns it on. The clipboard text itself is not stored. */
    var shareClipboard: Boolean
        get() = prefs.getBoolean("shareClipboard", false)
        set(v) { prefs.edit().putBoolean("shareClipboard", v).apply() }

    var pasteRightAway: Boolean
        get() = prefs.getBoolean("pasteRightAway", true)
        set(v) { prefs.edit().putBoolean("pasteRightAway", v).apply() }

    var trackpadMode: Boolean
        get() = prefs.getBoolean("trackpadMode", false)
        set(v) { prefs.edit().putBoolean("trackpadMode", v).apply() }

    /** Touch scroll multiplier in quarter steps, with 4 preserving the original speed. */
    internal var touchScrollQuarters: Int
        get() = prefs.getInt("touchScrollQuarters", DEFAULT_TOUCH_SCROLL_QUARTERS)
            .takeIf { it in touchScrollRange } ?: DEFAULT_TOUCH_SCROLL_QUARTERS
        set(value) {
            if (value in touchScrollRange) prefs.edit().putInt("touchScrollQuarters", value).apply()
        }

    internal var viewerModeTiles: Boolean
        get() = prefs.getBoolean("viewerModeTiles", true)
        set(v) { prefs.edit().putBoolean("viewerModeTiles", v).apply() }

    /** An explicit or host-initiated disconnect survives process recreation. */
    var autoConnectHeld: Boolean
        get() = prefs.getBoolean("autoConnectHeld", false)
        set(v) { prefs.edit().putBoolean("autoConnectHeld", v).apply() }

    /** The Mac the person last chose. Auto-connect uses this id, never a display name. */
    var selectedMacID: String?
        get() = prefs.getString("selectedMac", null)
        set(v) {
            if (v == null) prefs.edit().remove("selectedMac").apply()
            else prefs.edit().putString("selectedMac", v).apply()
        }
}
