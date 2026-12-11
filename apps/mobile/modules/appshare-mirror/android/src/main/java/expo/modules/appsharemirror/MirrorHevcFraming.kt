package expo.modules.appsharemirror

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

/**
 * HEVC framing for the Mirror Android decoder slice: kind 0 parameter sets and
 * kind 1 access units exactly as the host sends them.
 *
 * Ported from Sill for Android, `protocol/src/main/kotlin/sill/protocol/Hevc.kt`
 * and `Wire.kt` at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02 (the same native
 * reference the Apple decoder slice ports). Sill for Android is Apache-2.0:
 *
 *   Sill for Android (unofficial), Copyright 2026 Rahim Nathwani.
 *   The wire protocol it implements is Sill's, Copyright 2026 Noah Saffer,
 *   licensed Apache-2.0. This file is an adaptation for the AppShare Mirror
 *   module; the parsing and SPS math are the native ones.
 *
 * What is kept: the kind 0 layout (`nalLen(1) count(1)` then per set
 * `length(2) bytes`), Annex B conversion for MediaCodec, the SPS picture-size
 * reader with cropping, its bit reader, and the 14-byte message header
 * (`kind(1) timestamp(8) keyframe(1) payloadLength(4)`), with the native
 * 32 MiB frame / 4 MiB other payload caps.
 *
 * What this slice adds: validation before allocation (no partial Annex B, no
 * oversized copy), coded-dimension and pixel caps, a strict NAL header check,
 * and an IRAP check that excludes the reserved IRAP types 22-23 and is used
 * only to recognize a keyframe the legacy seam cannot flag.
 */
class MirrorHevcParameterSets private constructor(
  val nalLength: Int,
  val sets: List<ByteArray>,
) {
  /** All sets with start codes: MediaCodec's `csd-0`. */
  fun annexB(): ByteArray {
    val out = ByteArrayOutputStream()
    for (set in sets) {
      out.write(MirrorHevc.START_CODE)
      out.write(set)
    }
    return out.toByteArray()
  }

  /** The SPS, if the host announced one: NAL type 33. */
  fun sps(): ByteArray? =
    sets.firstOrNull { set ->
      set.isNotEmpty() && ((set[0].toInt() shr 1) and 0x3F) == MirrorHevc.NAL_TYPE_SPS
    }

  fun sameAs(other: MirrorHevcParameterSets?): Boolean =
    other != null && other.nalLength == nalLength && other.sets.size == sets.size &&
      sets.indices.all { sets[it].contentEquals(other.sets[it]) }

  /**
   * The stream size this kind 0 can safely configure, or null. Requires at
   * least one VPS, one SPS and one PPS and no other NAL types, and every SPS
   * must parse to the same capped size: MediaCodec may select any SPS it was
   * handed, so checking only the first one would not bound the picture.
   */
  fun validatedSize(): MirrorHevc.Size? {
    val types = sets.map { (it[0].toInt() shr 1) and 0x3F }
    if (types.any { it !in 32..34 }) return null
    if (32 !in types || 33 !in types || 34 !in types) return null
    val sizes = sets.filterIndexed { index, _ -> types[index] == 33 }.map {
      MirrorHevc.spsSize(it) ?: return null
    }
    val first = sizes.first()
    if (sizes.any { it != first }) return null
    return first
  }

  companion object {
    /** The host sends VPS/SPS/PPS; the cap bounds a hostile or broken count. */
    const val MAX_SETS = 32

    /**
     * Parses one kind 0 payload. Null when it is not exactly the host's
     * encoding: a bad length prefix, an empty set, a set with its NAL header's
     * forbidden bit set, a truncated set, or bytes left over after the
     * announced sets. The caller keeps its previous sets.
     */
    fun decode(payload: ByteArray): MirrorHevcParameterSets? {
      if (payload.size < 2 || payload.size > MirrorHevc.MAX_OTHER_PAYLOAD) return null
      val nalLength = payload[0].toInt() and 0xFF
      val count = payload[1].toInt() and 0xFF
      if (nalLength !in 1..4 || count == 0 || count > MAX_SETS) return null
      var offset = 2
      val sets = ArrayList<ByteArray>(count)
      repeat(count) {
        if (payload.size < offset + 2) return null
        val length = ((payload[offset].toInt() and 0xFF) shl 8) or
          (payload[offset + 1].toInt() and 0xFF)
        offset += 2
        if (length == 0 || payload.size < offset + length) return null
        if (payload[offset].toInt() and 0x80 != 0) return null
        sets.add(payload.copyOfRange(offset, offset + length))
        offset += length
      }
      if (offset != payload.size) return null
      return MirrorHevcParameterSets(nalLength, sets)
    }
  }
}

/**
 * One whole wire message: the host's 14-byte header and its payload. The
 * current transport seam strips the header before `MirrorFrameDecoder`, so a
 * transport that keeps the raw message parses it here and passes [keyframe]
 * to `MirrorHevcDecoder.submit` - that byte is the only authoritative
 * keyframe flag. The per-kind payload cap is checked before any copy.
 */
data class MirrorStreamMessage(
  val kind: Int,
  val timestampSeconds: Double,
  val keyframe: Boolean,
  val payload: ByteArray,
) {
  companion object {
    const val HEADER_LENGTH = 14

    /**
     * Null unless the kind's payload cap and the announced length both hold
     * for the bytes that follow.
     */
    fun parse(message: ByteArray): MirrorStreamMessage? {
      if (message.size < HEADER_LENGTH) return null
      val buffer = ByteBuffer.wrap(message)
      val kind = buffer.get().toInt() and 0xFF
      val timestamp = buffer.getDouble()
      // The wire writes 1 for a keyframe and 0 otherwise; anything else is
      // not a keyframe, exactly as the native reader decides.
      val keyframe = buffer.get() == 1.toByte()
      val length = buffer.getInt().toLong() and 0xFFFFFFFFL
      if (length > MirrorHevc.maxPayloadFor(kind).toLong()) return null
      if (length != (message.size - HEADER_LENGTH).toLong()) return null
      return MirrorStreamMessage(
        kind = kind,
        timestampSeconds = timestamp,
        keyframe = keyframe,
        payload = message.copyOfRange(HEADER_LENGTH, message.size),
      )
    }
  }
}

object MirrorHevc {
  val START_CODE = byteArrayOf(0, 0, 0, 1)

  const val NAL_TYPE_SPS = 33

  /**
   * HEVC IRAP NAL types that are a random access point: BLA 16-18, IDR 19-20,
   * CRA 21. Types 22-23 are reserved IRAP VCL and are not treated as a
   * keyframe.
   */
  const val NAL_TYPE_IRAP_MIN = 16
  const val NAL_TYPE_IRAP_MAX = 21

  /** Caps from the native wire reader. */
  const val MAX_FRAME_PAYLOAD = 32 shl 20
  const val MAX_OTHER_PAYLOAD = 4 shl 20

  /** One HEVC access unit is a handful of NAL units; this bounds a hostile one. */
  const val MAX_NAL_UNITS = 4096

  /** Coded-dimension and decoded-area caps, checked before any codec allocation. */
  const val MAX_DIMENSION = 8192
  const val MAX_CODED_PIXELS = 33_554_432L // 8K-class 7680x4320 = 33_177_600

  fun maxPayloadFor(kind: Int): Int = if (kind == 1) MAX_FRAME_PAYLOAD else MAX_OTHER_PAYLOAD

  /** The picture's displayed size from an SPS NAL unit, cropping included. */
  data class Size(val width: Int, val height: Int, val codedWidth: Int, val codedHeight: Int)

  /**
   * Rewrites one length-prefixed access unit as Annex B, into a new array of
   * the exact size. Null if malformed: empty input, a bad prefix width, a
   * zero or truncated NAL, a forbidden-bit header, too many NAL units, or an
   * output over the frame cap. Nothing is allocated before the whole unit
   * validates.
   */
  fun toAnnexB(frame: ByteArray, nalLength: Int): ByteArray? {
    if (frame.isEmpty() || nalLength !in 1..4) return null
    var offset = 0
    var count = 0
    var outSize = 0L
    while (offset < frame.size) {
      if (offset + nalLength > frame.size) return null
      var length = 0L
      for (i in 0 until nalLength) {
        length = (length shl 8) or (frame[offset + i].toLong() and 0xFF)
      }
      offset += nalLength
      if (length <= 0 || offset + length > frame.size) return null
      if (frame[offset].toInt() and 0x80 != 0) return null
      count++
      if (count > MAX_NAL_UNITS) return null
      outSize += START_CODE.size + length
      if (outSize > MAX_FRAME_PAYLOAD.toLong()) return null
      offset += length.toInt()
    }
    if (count == 0) return null
    val out = ByteArray(outSize.toInt())
    var read = 0
    var write = 0
    while (read < frame.size) {
      var length = 0
      for (i in 0 until nalLength) length = (length shl 8) or (frame[read + i].toInt() and 0xFF)
      read += nalLength
      START_CODE.copyInto(out, write)
      write += START_CODE.size
      frame.copyInto(out, write, read, read + length)
      write += length
      read += length
    }
    return out
  }

  /**
   * True when one access unit carries a VPS/SPS/PPS that is not exactly one
   * of the configured sets. In-band parameter sets would change the codec's
   * configuration behind the tracked kind 0, so such a unit is refused.
   */
  fun untrackedParameterSets(
    frame: ByteArray,
    nalLength: Int,
    configured: MirrorHevcParameterSets,
  ): Boolean {
    if (nalLength !in 1..4) return true
    var offset = 0
    while (offset < frame.size) {
      if (offset + nalLength > frame.size) return true
      var length = 0L
      for (i in 0 until nalLength) {
        length = (length shl 8) or (frame[offset + i].toLong() and 0xFF)
      }
      offset += nalLength
      if (length <= 0 || offset + length > frame.size) return true
      val type = (frame[offset].toInt() shr 1) and 0x3F
      if (type in 32..34) {
        val nal = frame.copyOfRange(offset, offset + length.toInt())
        if (configured.sets.none { it.contentEquals(nal) }) return true
      }
      offset += length.toInt()
    }
    return false
  }

  /**
   * True when one length-prefixed access unit contains an IRAP NAL (16-21).
   * This only recognizes a keyframe; it never promotes a non-IRAP picture.
   * The wire header's keyframe flag stays authoritative when the caller has it.
   */
  fun hasIrap(frame: ByteArray, nalLength: Int): Boolean {
    if (frame.isEmpty() || nalLength !in 1..4) return false
    var offset = 0
    while (offset < frame.size) {
      if (offset + nalLength > frame.size) return false
      var length = 0L
      for (i in 0 until nalLength) {
        length = (length shl 8) or (frame[offset + i].toLong() and 0xFF)
      }
      offset += nalLength
      if (length <= 0 || offset + length > frame.size) return false
      if (frame[offset].toInt() and 0x80 != 0) return false
      val type = (frame[offset].toInt() shr 1) and 0x3F
      if (type in NAL_TYPE_IRAP_MIN..NAL_TYPE_IRAP_MAX) return true
      offset += length.toInt()
    }
    return false
  }

  /**
   * The picture's displayed size from an SPS NAL unit (with its 2-byte
   * header). Null for a malformed SPS, a crop that leaves no picture, or a
   * size over the dimension/area caps; never throws.
   */
  fun spsSize(nal: ByteArray): Size? = try {
    val reader = BitReader(unescape(nal, 2))
    reader.skip(4)                                  // sps_video_parameter_set_id
    val maxSubLayersMinus1 = reader.bits(3)
    reader.skip(1)                                  // sps_temporal_id_nesting_flag
    profileTierLevel(reader, maxSubLayersMinus1)
    reader.ue()                                     // sps_seq_parameter_set_id
    val chroma = reader.ue()
    var separate = false
    if (chroma == 3) separate = reader.bits(1) == 1
    val width = reader.ue()
    val height = reader.ue()
    var left = 0
    var right = 0
    var top = 0
    var bottom = 0
    if (reader.bits(1) == 1) {
      left = reader.ue()
      right = reader.ue()
      top = reader.ue()
      bottom = reader.ue()
    }
    val (subWidth, subHeight) = when {
      separate || chroma == 0 -> 1 to 1
      chroma == 1 -> 2 to 2
      chroma == 2 -> 2 to 1
      else -> 1 to 1
    }
    val cropWidth = (left.toLong() + right.toLong()) * subWidth
    val cropHeight = (top.toLong() + bottom.toLong()) * subHeight
    if (width <= cropWidth || height <= cropHeight) {
      null
    } else {
      Size(
        (width - cropWidth).toInt(),
        (height - cropHeight).toInt(),
        width,
        height,
      ).takeIf {
        it.codedWidth in 16..MAX_DIMENSION && it.codedHeight in 16..MAX_DIMENSION &&
          it.width > 0 && it.height > 0 &&
          it.codedWidth.toLong() * it.codedHeight <= MAX_CODED_PIXELS
      }
    }
  } catch (_: RuntimeException) {
    null
  }

  private fun profileTierLevel(reader: BitReader, maxSubLayersMinus1: Int) {
    reader.skip(88)          // general profile space, tier, idc, compatibility flags, flags
    reader.skip(8)           // general_level_idc
    val profilePresent = BooleanArray(maxSubLayersMinus1)
    val levelPresent = BooleanArray(maxSubLayersMinus1)
    for (i in 0 until maxSubLayersMinus1) {
      profilePresent[i] = reader.bits(1) == 1
      levelPresent[i] = reader.bits(1) == 1
    }
    if (maxSubLayersMinus1 > 0) for (i in maxSubLayersMinus1 until 8) reader.skip(2)
    for (i in 0 until maxSubLayersMinus1) {
      if (profilePresent[i]) reader.skip(88)
      if (levelPresent[i]) reader.skip(8)
    }
  }

  /** RBSP from a NAL unit: drops the header and every emulation-prevention 0x03 after 00 00. */
  private fun unescape(nal: ByteArray, headerBytes: Int): ByteArray {
    val out = ByteArrayOutputStream(nal.size)
    var zeros = 0
    for (i in headerBytes until nal.size) {
      val byte = nal[i].toInt() and 0xFF
      if (zeros >= 2 && byte == 3) {
        zeros = 0
        continue
      }
      out.write(byte)
      zeros = if (byte == 0) zeros + 1 else 0
    }
    return out.toByteArray()
  }

  private class BitReader(private val data: ByteArray) {
    private var position = 0

    fun bits(count: Int): Int {
      var value = 0
      repeat(count) {
        val byte = data[position ushr 3].toInt() and 0xFF
        value = (value shl 1) or ((byte shr (7 - (position and 7))) and 1)
        position++
      }
      return value
    }

    fun skip(count: Int) {
      if ((position + count + 7) / 8 > data.size) throw IndexOutOfBoundsException()
      position += count
    }

    fun ue(): Int {
      var zeros = 0
      while (bits(1) == 0) {
        zeros++
        if (zeros > 31) throw IndexOutOfBoundsException()
      }
      // Long arithmetic: a 31-zero prefix plus its suffix can exceed Int.
      val value = ((1L shl zeros) - 1L) + bits(zeros).toLong()
      if (value > Int.MAX_VALUE) throw IndexOutOfBoundsException()
      return value.toInt()
    }
  }
}
