package expo.modules.appsharenetwork

import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.Build
import expo.modules.appsharelan.BuildConfig
import java.io.File

/**
 * Debug builds on an Android emulator only: the Mac running the emulator is
 * the emulator's host, reachable at the NAT gateway [HOST] (10.0.2.2), which
 * is on-link in the emulator's own 10.0.2.0/24. A real device has no such
 * gateway, and a release build never reads this file, so both keep exactly
 * today's behaviour.
 *
 * The script that drives the emulator writes `port`, an optional `name` and
 * the Mac's TXT records (`r`, `p`) as `key=value` lines into [FILE] under the
 * app's external files directory. The host itself is never taken from the
 * file: it is always the emulator gateway.
 */
internal object EmulatorHostRoute {
  const val HOST = "10.0.2.2"
  const val FILE = "emu-host-route.txt"

  data class Route(val name: String, val port: Int, val txt: Map<String, String>)

  /** The compile-time (debug) and runtime (emulator) gate, as one decision. */
  fun enabled(isDebug: Boolean, fingerprint: String, hardware: String, qemu: String): Boolean =
    isDebug && isEmulator(fingerprint, hardware, qemu)

  fun isEmulator(fingerprint: String, hardware: String, qemu: String): Boolean =
    qemu == "1" ||
      fingerprint.startsWith("google/sdk_gphone") ||
      fingerprint.startsWith("generic") ||
      hardware == "ranchu" ||
      hardware == "goldfish"

  /**
   * One route from the file's lines. A line without `=`, an empty key and
   * every unknown key is a TXT record entry (so `r`/`p` pass through
   * verbatim); `port` must be a real port. Null when no usable port is there.
   */
  fun parse(text: String): Route? {
    val values = LinkedHashMap<String, String>()
    for (line in text.lineSequence()) {
      val entry = line.trim()
      if (entry.isEmpty() || entry.startsWith("#")) continue
      val separator = entry.indexOf('=')
      if (separator <= 0) continue
      values[entry.substring(0, separator)] = entry.substring(separator + 1)
    }
    val port = values["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
    val name = values["name"]?.takeIf { it.isNotBlank() } ?: "Mac"
    val txt = values.filterKeys { it != "port" && it != "name" }
    return Route(name, port, txt)
  }

  /** Null unless the debug emulator gate is on and the file holds a port. */
  fun read(context: Context): Route? {
    val debuggable = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
    if (!enabled(BuildConfig.DEBUG && debuggable, Build.FINGERPRINT, Build.HARDWARE, qemu())) return null
    val file = File(context.getExternalFilesDir(null), FILE)
    return try {
      if (!file.isFile) null else parse(file.readText())
    } catch (_: Exception) {
      null
    }
  }

  // ro.kernel.qemu is the emulator marker; Build's own fields cover the rest.
  private fun qemu(): String = try {
    val properties = Class.forName("android.os.SystemProperties")
    properties.getMethod("get", String::class.java).invoke(null, "ro.kernel.qemu") as? String ?: ""
  } catch (_: Exception) {
    ""
  }
}

/** The one admission rule for the static host route, kept pure for tests. */
internal object EnrollmentPolicy {
  /**
   * Enrollment may take any Mac that shows a code. A Saved Mac is shown only
   * when the advertised tag is the exact recognition tag of one current saved
   * owner; a stale or foreign tag yields no route.
   */
  fun hostRouteAccepted(enrolling: Boolean, tag: String, saved: List<LanOwner>): Boolean =
    enrolling || LanDiscoverySeam.matchSaved(tag, saved) != null
}
