package expo.modules.appsharemirror

import java.nio.ByteBuffer
import java.util.Base64
import org.json.JSONObject

/** The primary desktop's independent, picture-scoped audio permissions. */
data class MirrorAudioOffer(
  val scope: String, val sound: String, val mic: String, val soundRequest: String?, val micRequest: String?,
  val micNotice: String? = null,
) {
  companion object {
    fun parse(list: JSONObject): MirrorAudioOffer? {
      val audio = list.optJSONObject("mirrorAudio") ?: return null
      if (audio.opt("version") != 1) return null
      val scope = audio.opt("scope") as? String ?: return null
      if (!MirrorMirrorGrant.isDisplayID(scope)) return null
      val sound = audio.opt("sound") as? String ?: return null
      val mic = audio.opt("mic") as? String ?: return null
      val states = setOf("off", "pending", "on", "denied", "unavailable")
      if (sound !in states || mic !in states) return null
      val speaker = audio.opt("soundRequest") as? String
      val recorder = audio.opt("micRequest") as? String
      val notice = audio.opt("micNotice") as? String
      if (speaker != null && (!MirrorMirrorGrant.isDisplayID(speaker) || speaker == scope || speaker == recorder)) return null
      if (recorder != null && (!MirrorMirrorGrant.isDisplayID(recorder) || recorder == scope)) return null
      if (sound != "off" && sound != "unavailable" && speaker == null ||
        mic != "off" && mic != "unavailable" && recorder == null
      ) return null
      if (sound == "on" && list.opt("scopedAudio") != scope) return null
      if (mic == "on" && (list.opt("microphone") != 1 || list.opt("scopedMic") != recorder)) return null
      return MirrorAudioOffer(scope, sound, mic, speaker, recorder, notice)
    }
  }
}

data class MirrorAudioStatus(
  val revision: String, val sound: String, val mic: String, val micNotice: String? = null,
)

internal object MirrorAudioWire {
  const val PCM = "pcm-s16le"
  const val SAMPLES = 480
  const val SAMPLE_RATE = 48_000
  const val PACKET_BYTES = SAMPLES * 2
  const val MAX_SOUND_BYTES = 16_384

  fun permission(scope: String, id: String, feature: String, enabled: Boolean) =
    JSONObject().put("scope", scope).put("request", id).put("feature", feature).put("enabled", enabled)
      .toString().toByteArray()

  fun listen(scope: String, id: String, enabled: Boolean) =
    JSONObject().put("grant", scope).put("subscription", id).put("listen", enabled).toString().toByteArray()

  fun claim(id: String) = id.toByteArray() + byteArrayOf(1) + """{"claim":true}""".toByteArray()
  fun end(id: String) = id.toByteArray() + byteArrayOf(3)

  /** The source map's status fields: only a replaced notice rides an off microphone. */
  fun statusPayload(status: MirrorAudioStatus): Map<String, Any?> = buildMap {
    put("revision", status.revision)
    put("sound", status.sound)
    put("mic", status.mic)
    if (status.mic == "off" && status.micNotice == "replaced") put("micNotice", "replaced")
  }

  fun format(id: String, epoch: Int) = id.toByteArray() + byteArrayOf(1) +
    JSONObject().put("codec", PCM).put("sampleRate", SAMPLE_RATE).put("channels", 1)
      .put("framesPerPacket", SAMPLES).put("primingFrames", 0).put("epoch", epoch)
      .put("bitrate", 768000).toString().toByteArray()

  fun pcm(id: String, epoch: Int, seq: Int, samples: ByteArray): ByteArray {
    val count = samples.size / PACKET_BYTES
    require(count in 1..10 && samples.size == count * PACKET_BYTES)
    val body = ByteBuffer.allocate(36 + 9 + count * (2 + PACKET_BYTES))
    body.put(id.toByteArray()).put(2).putShort(epoch.toShort()).putInt(seq)
      .put(if (seq == 0) 1.toByte() else 0.toByte()).put(count.toByte())
    repeat(count) { body.putShort(PACKET_BYTES.toShort()).put(samples, it * PACKET_BYTES, PACKET_BYTES) }
    return body.array()
  }

  fun micState(data: ByteArray, id: String): String? {
    val root = try {
      val text = data.decodeToString(throwOnInvalidSequence = true)
      require(TerminalJson.depthWithin(text))
      JSONObject(text).also { requireWindowJson(text, it, 8) }
    } catch (_: Exception) { return null }
    if (root.opt("scopedMic") != id) return null
    val mic = root.optJSONObject("microphone") ?: return "unavailable"
    val state = mic.opt("state") as? String ?: return "unavailable"
    if (state != "inUse") return state
    val codecs = mic.optJSONArray("codecs") ?: return "unavailable"
    return if ((0 until codecs.length()).any { codecs.opt(it) == PCM }) state else "unavailable"
  }

  data class SoundFormat(val epoch: Int, val frames: Int, val priming: Int, val config: ByteArray)
  data class Packets(val epoch: Int, val sequence: Int, val start: Boolean, val packets: List<ByteArray>)

  /** Kind 43 uses Sill's desktop AAC-ELD format. Only a format binds subsequent binary packets. */
  fun soundFormat(payload: ByteArray, scope: String, id: String): SoundFormat? {
    require(payload.size in 2..4096 && payload[0].toInt() == 1)
    val text = payload.decodeToString(1, throwOnInvalidSequence = true)
    require(TerminalJson.depthWithin(text))
    val json = JSONObject(text)
    requireWindowJson(text, json, 3)
    if (json.opt("grant") != scope || json.opt("subscription") != id) return null
    require(json.opt("source") == "desktop" && json.opt("codec") == "aac-eld")
    require(json.opt("channels") == 2 && json.opt("sampleRate") == SAMPLE_RATE)
    val epoch = json.get("epoch") as Int
    val frames = json.get("framesPerPacket") as Int
    val priming = json.get("primingFrames") as Int
    require(epoch in 0..65535 && (frames == 480 || frames == 512) && priming in 0 until frames)
    val cookie = Base64.getDecoder().decode(json.get("cookie") as String)
    val config = if (cookie.firstOrNull()?.toInt() == 3) decoderConfig(cookie) else cookie
    require(config.size in 4..64 && config[0] == 0xf8.toByte() && config[1] == 0xe6.toByte())
    require(config[2].toInt() == if (frames == 480) 0x50 else 0x40)
    return SoundFormat(epoch, frames, priming, config)
  }

  // AudioToolbox may wrap the AudioSpecificConfig inside an MPEG-4 ES descriptor.
  private fun decoderConfig(cookie: ByteArray): ByteArray {
    val bytes = ByteBuffer.wrap(cookie)
    fun descriptor(tag: Int) {
      require(bytes.get().toInt() == tag)
      var length = 0
      repeat(4) {
        val octet = bytes.get().toInt() and 255
        length = length * 128 + (octet and 127)
        if (octet < 128) {
          require(length <= bytes.remaining())
          bytes.limit(bytes.position() + length)
          return
        }
      }
      throw IllegalArgumentException()
    }
    descriptor(3)
    bytes.short
    require(bytes.get().toInt() and 0xe0 == 0)
    descriptor(4)
    require(bytes.get().toInt() == 0x40)
    bytes.position(bytes.position() + 12)
    descriptor(5)
    return ByteArray(bytes.remaining()).also { bytes.get(it) }
  }

  fun soundPackets(data: ByteArray): Packets {
    require(data.size in 9..MAX_SOUND_BYTES)
    val bytes = ByteBuffer.wrap(data)
    require(bytes.get().toInt() == 2)
    val epoch = bytes.short.toInt() and 65535
    val sequence = bytes.int
    val start = bytes.get().toInt() and 1 == 1
    val count = bytes.get().toInt() and 255
    require(count > 0)
    val packets = List(count) {
      val length = bytes.short.toInt() and 65535
      require(length in 1..bytes.remaining())
      ByteArray(length).also { bytes.get(it) }
    }
    require(!bytes.hasRemaining())
    return Packets(epoch, sequence, start, packets)
  }
}
