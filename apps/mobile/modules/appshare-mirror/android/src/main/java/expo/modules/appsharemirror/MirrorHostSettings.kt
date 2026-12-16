package expo.modules.appsharemirror

import org.json.JSONArray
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
  /**
   * The values a device may pick, when this Mac says them. It is an optional
   * later field: null means this build's copy of the Mac's menu choices
   * (`SettingsChoices`), which is what hosts before it offer.
   */
  val choices: MirrorSettingsChoices? = null,
)

/** The Mac's own menu choices, as a host that sends them lists them. */
data class MirrorSettingsChoices(
  val maxFPS: List<Int>? = null,
  val captureScale: List<Double>? = null,
  val bitrate: List<Int>? = null,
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
 * One stream field a device may change: the kind 17 key, how kind 16 reports
 * it, and the choices it may be set to.
 */
enum class MirrorQualityField(val key: String) {
  MAX_FPS("maxFPS"),
  BITRATE("bitrate"),
  CAPTURE_SCALE("captureScale"),
  ;

  /** This field's value in [settings]. */
  fun read(settings: MirrorHostSettings): Double = when (this) {
    MAX_FPS -> settings.maxFPS.toDouble()
    BITRATE -> settings.bitrate.toDouble()
    CAPTURE_SCALE -> settings.captureScale
  }

  /** What the Mac offers for this field: its own list when it sends one, else its menu's. */
  fun choicesOf(settings: MirrorHostSettings): List<Double> = when (this) {
    MAX_FPS -> settings.maxFPSChoices().map(Int::toDouble)
    BITRATE -> settings.bitrateChoices().map(Int::toDouble)
    CAPTURE_SCALE -> settings.captureScaleChoices()
  }

  /** The exact value this field can send, or null when [value] is not one. */
  fun exact(value: Double): Double? = when (this) {
    MAX_FPS, BITRATE ->
      value.takeIf { it.isFinite() && it % 1.0 == 0.0 && it >= 1.0 && it <= Int.MAX_VALUE }
    CAPTURE_SCALE -> value.takeIf { it.isFinite() && it > 0.0 }
  }

  /** One kind 17 change naming this field alone. */
  internal fun changeTo(value: Double): MirrorSettingsChange = when (this) {
    MAX_FPS -> MirrorSettingsChange(maxFPS = value.toInt())
    BITRATE -> MirrorSettingsChange(bitrate = value.toInt())
    CAPTURE_SCALE -> MirrorSettingsChange(captureScale = value)
  }
}

/**
 * Bitrate presets, per 60 fps: StreamProtocol's `QualityPreset` raw values,
 * ascending. They are what the Mac accepts from a device
 * (`SettingsChoices.bitrate`) and what the UI names. Kept here beside the
 * parser so one list serves validation and the payload.
 */
internal val MIRROR_QUALITY_PRESETS = intArrayOf(
  4_000_000, 8_000_000, 15_000_000, 25_000_000, 40_000_000, 80_000_000, 150_000_000,
)

/** `SettingsChoices.maxFPS`: a host that does not list its choices offers these. */
internal val MIRROR_MAX_FPS_CHOICES = listOf(60, 120)

/** `SettingsChoices.captureScale`: 2 = Retina, 1 = Standard. */
internal val MIRROR_CAPTURE_SCALE_CHOICES = listOf(2.0, 1.0)

/** The frame rate limits this Mac offers: its own list when it sent one. */
internal fun MirrorHostSettings.maxFPSChoices(): List<Int> =
  choices?.maxFPS?.takeIf { it.isNotEmpty() } ?: MIRROR_MAX_FPS_CHOICES

/** The capture scales this Mac offers: its own list when it sent one. */
internal fun MirrorHostSettings.captureScaleChoices(): List<Double> =
  choices?.captureScale?.takeIf { it.isNotEmpty() } ?: MIRROR_CAPTURE_SCALE_CHOICES

/** The bitrates this Mac offers: its own list when it sent one. */
internal fun MirrorHostSettings.bitrateChoices(): List<Int> =
  choices?.bitrate?.takeIf { it.isNotEmpty() } ?: MIRROR_QUALITY_PRESETS.toList()

private const val MAX_BITRATE = 200_000_000

/** Parses a kind 16 payload. Null when it is not the host's JSON. */
internal fun parseMirrorHostSettings(payload: ByteArray): MirrorHostSettings? = try {
  val text = payload.decodeToString(throwOnInvalidSequence = true)
  require(TerminalJson.depthWithin(text))
  val root = JSONObject(text)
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
    // Advisory, so a malformed list is ignored rather than rejecting the
    // settings: an older host never sends it and a newer shape must not
    // cost the device its whole quality section.
    choices = root.settingsObjectOrNull("choices")?.let { mirrorSettingsChoices(it) },
  )
} catch (_: Exception) {
  null
}

private fun mirrorSettingsChoices(json: JSONObject): MirrorSettingsChoices? = try {
  MirrorSettingsChoices(
    maxFPS = json.settingsIntArrayOrNull("maxFPS", 1, 1_000),
    captureScale = json.settingsScaleArrayOrNull("captureScale"),
    bitrate = json.settingsIntArrayOrNull("bitrate", 1, MAX_BITRATE),
  )
} catch (_: Exception) {
  null
}

/**
 * One kind 17 `HostSettingsChange`: only the fields it names, plus the token
 * the Mac echoes as `answering`. Resolution, frame rate and bitrate never
 * ride together unless one change asks for them together; a quality pick
 * never resets the picture's size or restarts the connection.
 */
internal data class MirrorSettingsChange(
  val maxFPS: Int? = null,
  val bitrate: Int? = null,
  val captureScale: Double? = null,
) {
  val isEmpty: Boolean get() = maxFPS == null && bitrate == null && captureScale == null
}

internal fun mirrorSettingsChange(token: Int, change: MirrorSettingsChange): ByteArray {
  require(token > 0)
  require(!change.isEmpty)
  val json = JSONObject().put("token", token)
  change.maxFPS?.let { json.put("maxFPS", it) }
  change.bitrate?.let { json.put("bitrate", it) }
  change.captureScale?.let { json.put("captureScale", it) }
  return json.toString().toByteArray(Charsets.UTF_8)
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

private fun JSONObject.settingsIntArrayOrNull(key: String, minimum: Int, maximum: Int): List<Int>? {
  if (!has(key) || isNull(key)) return null
  val array = get(key) as? JSONArray ?: throw IllegalArgumentException("not an array: $key")
  return (0 until array.length()).map { index ->
    val value = array.get(index) as? Number ?: throw IllegalArgumentException("not a number: $key")
    val exact = value.toDouble()
    require(exact % 1.0 == 0.0)
    exact.toInt().also { require(it in minimum..maximum) }
  }.distinct()
}

private fun JSONObject.settingsScaleArrayOrNull(key: String): List<Double>? {
  if (!has(key) || isNull(key)) return null
  val array = get(key) as? JSONArray ?: throw IllegalArgumentException("not an array: $key")
  return (0 until array.length()).map { index ->
    val value = array.get(index) as? Number ?: throw IllegalArgumentException("not a number: $key")
    value.toDouble().also { require(it.isFinite() && it > 0.0) }
  }.distinct()
}
