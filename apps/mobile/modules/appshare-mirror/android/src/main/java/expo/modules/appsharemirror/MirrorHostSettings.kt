package expo.modules.appsharemirror

import org.json.JSONObject

/**
 * The Mac's settings as kind 16 carries them, in the part a quality control
 * reads and confirms (`HostSettingsState`, StreamProtocol/HostSettings.swift).
 *
 * `bitrate` is the target this connection's control sets: the home quality,
 * or the away one for a connection the Mac counts as away. `stream` is the
 * pipeline as it last started, so a change is confirmed by the target first
 * and by the running encoder when the Mac restarts it. Unknown fields are
 * ignored; a field this file reads with the wrong type rejects the whole
 * message, as Swift's decoder does.
 */
data class MirrorHostSettings(
  val bitrate: Int,
  val maxFPS: Int,
  val captureScale: Double,
  val stream: MirrorRunningStream?,
  val away: MirrorAwayQuality?,
  /** Set only in the Mac's reply to one device's change: that change's token. */
  val answering: Int?,
)

/** The pipeline as it runs: encoded pixels, rate and whole-Mbps target. */
data class MirrorRunningStream(
  val width: Int,
  val height: Int,
  val fps: Int,
  val mbps: Int,
)

/** The Mac's home and away qualities and which one this connection sets. */
data class MirrorAwayQuality(
  val homeBitrate: Int,
  val awayBitrate: Int,
  val thisConnectionAway: Boolean,
  val awayRunning: Boolean,
)

/**
 * Bitrate presets, per 60 fps: StreamProtocol's `QualityPreset` raw values,
 * ascending. They are what the Mac accepts from a device
 * (`SettingsChoices.bitrate`) and what the UI names. Kept here beside the
 * parser so one list serves validation and the payload.
 */
internal val MIRROR_QUALITY_PRESETS = intArrayOf(
  4_000_000, 8_000_000, 15_000_000, 25_000_000, 40_000_000, 80_000_000, 150_000_000,
)

private const val MAX_BITRATE = 200_000_000

/** Parses a kind 16 payload. Null when it is not the host's JSON. */
internal fun parseMirrorHostSettings(payload: ByteArray): MirrorHostSettings? = try {
  val root = JSONObject(payload.decodeToString(throwOnInvalidSequence = true))
  val settings = root.settingsObject("settings")
  MirrorHostSettings(
    bitrate = settings.settingsInt("bitrate", 1, MAX_BITRATE),
    maxFPS = settings.settingsInt("maxFPS", 1, 1_000),
    captureScale = settings.settingsScale("captureScale"),
    stream = root.settingsObjectOrNull("stream")?.let {
      MirrorRunningStream(
        width = it.settingsInt("width", 0, 16_384),
        height = it.settingsInt("height", 0, 16_384),
        fps = it.settingsInt("fps", 1, 1_000),
        mbps = it.settingsInt("mbps", 0, 100_000),
      )
    },
    away = root.settingsObjectOrNull("away")?.let {
      MirrorAwayQuality(
        homeBitrate = it.settingsInt("homeBitrate", 1, MAX_BITRATE),
        awayBitrate = it.settingsInt("awayBitrate", 1, MAX_BITRATE),
        thisConnectionAway = it.settingsBoolean("thisConnectionAway"),
        awayRunning = it.settingsBoolean("awayRunning"),
      )
    },
    answering = root.settingsIntOrNull("answering"),
  )
} catch (_: Exception) {
  null
}

/**
 * One kind 17 `HostSettingsChange`: only the bitrate, plus the token the Mac
 * echoes as `answering`. Resolution, frame rate and every other control stay
 * out: a quality pick never resets the picture's size or restarts the
 * connection.
 */
internal fun mirrorSettingsChange(token: Int, bitrate: Int): ByteArray {
  require(token > 0)
  require(bitrate in MIRROR_QUALITY_PRESETS)
  return JSONObject().put("token", token).put("bitrate", bitrate).toString().toByteArray(Charsets.UTF_8)
}

private fun JSONObject.settingsObject(key: String): JSONObject =
  get(key) as? JSONObject ?: throw IllegalArgumentException("not an object: $key")

private fun JSONObject.settingsObjectOrNull(key: String): JSONObject? {
  if (!has(key) || isNull(key)) return null
  return settingsObject(key)
}

// Android's JSONObject.getInt coerces strings and truncates decimals.
private fun JSONObject.settingsInt(key: String, minimum: Int, maximum: Int): Int {
  val value = get(key) as? Number ?: throw IllegalArgumentException("not a number: $key")
  val exact = value.toDouble()
  require(exact % 1.0 == 0.0)
  return exact.toInt().also { require(it in minimum..maximum) }
}

private fun JSONObject.settingsIntOrNull(key: String): Int? {
  if (!has(key) || isNull(key)) return null
  return settingsInt(key, 0, Int.MAX_VALUE)
}

private fun JSONObject.settingsBoolean(key: String): Boolean =
  get(key) as? Boolean ?: throw IllegalArgumentException("not a boolean: $key")

private fun JSONObject.settingsScale(key: String): Double {
  val value = get(key) as? Number ?: throw IllegalArgumentException("not a number: $key")
  return value.toDouble().also { require(it.isFinite() && it > 0.0) }
}
