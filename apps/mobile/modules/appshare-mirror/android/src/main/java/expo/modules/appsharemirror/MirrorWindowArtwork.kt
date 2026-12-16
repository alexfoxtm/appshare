package expo.modules.appsharemirror

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.util.Base64
import org.json.JSONObject

/** One picture crossing to JavaScript: the choice it belongs to and a bounded data URI. */
data class MirrorWindowArtwork(
  val offerId: String,
  val choiceId: String,
  val kind: String,
  val uri: String,
)

/** One kind 215 picture the phone kept: its choice, its kind and the exact image bytes. */
data class MirrorWindowArtworkIcon(
  val choiceId: String,
  val kind: String,
  val payloadBytes: Int,
  val image: ByteArray,
) {
  override fun equals(other: Any?): Boolean =
    other is MirrorWindowArtworkIcon && choiceId == other.choiceId && kind == other.kind &&
      payloadBytes == other.payloadBytes && image.contentEquals(other.image)

  override fun hashCode(): Int =
    ((choiceId.hashCode() * 31 + kind.hashCode()) * 31 + payloadBytes) * 31 + image.contentHashCode()
}

/**
 * The phone's side of window artwork on the exact-window link, kept pure so
 * unit tests can prove every refusal and clear rule. One instance is one live
 * choices list: a new list clears it, and nothing here touches disk or a log.
 */
class MirrorWindowArtworkStore {
  var offer: String? = null
    private set
  var generation: String? = null
    private set
  var choices: List<String> = emptyList()
    private set
  /** (Kind, choice) pairs reserved or accepted: at most one icon and one still per choice. */
  val received = mutableSetOf<ReceivedArtwork>()
  /** Payload bytes reserved or accepted, never above [MAX_TOTAL]. */
  var totalBytes = 0
    private set
  /** Accepted pictures in arrival order, as the facade serves them. */
  val accepted = mutableListOf<MirrorWindowArtwork>()
  private var asked: Pair<String, String>? = null
  /** Choice ids whose still was already asked under the live offer. */
  private val askedStills = mutableSetOf<String>()

  data class ReceivedArtwork(val kind: String, val choiceId: String)

  /**
   * Starts a list, or repeats it. True only for a new list, which resets the
   * pictures; a repeat keeps them. A rotated generation may ask again.
   */
  fun begin(offer: String, generation: String, choices: List<String>): Boolean {
    if (this.offer == offer && this.choices == choices) {
      this.generation = generation
      return false
    }
    reset()
    this.offer = offer
    this.generation = generation
    this.choices = choices
    return true
  }

  /** The one icon ask for this list, or null when this generation was already asked. */
  fun ask(): ByteArray? {
    val offer = offer ?: return null
    val generation = generation ?: return null
    if (choices.isEmpty()) return null
    if (asked == (offer to generation)) return null
    val payload = request(offer, generation) ?: return null
    asked = offer to generation
    return payload
  }

  /**
   * One drawn row's still ask, or null when the row is unknown, already asked
   * or the offer is not live. Repeats are ignored; a new list starts over.
   */
  fun askStill(choiceId: String): ByteArray? {
    val offer = offer ?: return null
    val generation = generation ?: return null
    if (choiceId !in choices || choiceId in askedStills) return null
    val payload = requestStill(offer, generation, choiceId) ?: return null
    askedStills += choiceId
    return payload
  }

  /**
   * Validates one kind 215 body and reserves its choice and bytes before the
   * asynchronous decode; [release] gives both back when the image is bad.
   * A PNG is an icon, a JPEG a still; the magic decides.
   */
  fun reserve(payload: ByteArray): MirrorWindowArtworkIcon? {
    if (payload.size < ID_BYTES * 2 + JPEG_SIGNATURE.size) return null
    if (payload.size > MAX_PAYLOAD || totalBytes + payload.size > MAX_TOTAL) return null
    val offer = asciiId(payload, 0) ?: return null
    val choice = asciiId(payload, ID_BYTES) ?: return null
    if (offer != this.offer || choice !in choices) return null
    val image = payload.copyOfRange(ID_BYTES * 2, payload.size)
    if (image.size > MAX_IMAGE) return null
    val kind = when {
      isPng(image) -> "icon"
      isJpeg(image) -> "still"
      else -> return null
    }
    val key = ReceivedArtwork(kind, choice)
    if (key in received) return null
    received += key
    totalBytes += payload.size
    return MirrorWindowArtworkIcon(choice, kind, payload.size, image)
  }

  /**
   * Keeps a decoded picture under the reservation [reserve] made. Returns what to
   * publish, or null when the list moved and the picture is dropped.
   */
  fun commit(icon: MirrorWindowArtworkIcon): MirrorWindowArtwork? {
    val offer = offer ?: return null
    val key = ReceivedArtwork(icon.kind, icon.choiceId)
    if (key !in received || accepted.any { it.choiceId == icon.choiceId && it.kind == icon.kind }) {
      return null
    }
    val prefix = if (icon.kind == "still") "data:image/jpeg;base64," else "data:image/png;base64,"
    val artwork = MirrorWindowArtwork(
      offerId = offer,
      choiceId = icon.choiceId,
      kind = icon.kind,
      uri = prefix + Base64.getEncoder().encodeToString(icon.image),
    )
    accepted += artwork
    return artwork
  }

  /** A failed decode drops the picture; the choice and its bytes are free again. */
  fun release(icon: MirrorWindowArtworkIcon) {
    if (!received.remove(ReceivedArtwork(icon.kind, icon.choiceId))) return
    totalBytes -= icon.payloadBytes
  }

  /** Gone on choose, close, lock, background, a new list or leaving. */
  fun clear() = reset()

  private fun reset() {
    offer = null
    generation = null
    choices = emptyList()
    received.clear()
    totalBytes = 0
    accepted.clear()
    asked = null
    askedStills.clear()
  }

  companion object {
    /** The transport refuses anything above this before allocating. */
    const val MAX_PAYLOAD = 65_536
    const val MAX_IMAGE = 16_384
    const val MAX_TOTAL = 262_144
    const val ID_BYTES = 36
    /** A still fits the thumbnail box the design captures: 208 by 132 at most. */
    const val STILL_MAX_WIDTH = 208
    const val STILL_MAX_HEIGHT = 132
    val PNG_SIGNATURE = byteArrayOf(
      0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    )
    val JPEG_SIGNATURE = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte())

    /**
     * Kind 202 `artwork`: exactly four string keys, at most 512 bytes. No
     * reply, no error and no end marker; an older Mac drops it and choose
     * still works. Only two canonical nonzero UUIDs that differ compose one.
     */
    fun request(offer: String, generation: String): ByteArray? {
      if (!isLiveId(offer) || !isLiveId(generation)) return null
      if (offer == generation) return null
      return JSONObject()
        .put("action", "artwork")
        .put("kind", "icon")
        .put("offer", offer)
        .put("generation", generation)
        .toString()
        .toByteArray(Charsets.UTF_8)
    }

    /**
     * One drawn row's still ask: the icon's four keys plus the choice, exactly
     * five string keys. The choice is a canonical nonzero UUID different from
     * both; anything else is dropped in silence, like a bad icon ask.
     */
    fun requestStill(offer: String, generation: String, choice: String): ByteArray? {
      if (!isLiveId(offer) || !isLiveId(generation) || !isLiveId(choice)) return null
      if (offer == generation || choice == offer || choice == generation) return null
      return JSONObject()
        .put("action", "artwork")
        .put("kind", "still")
        .put("offer", offer)
        .put("generation", generation)
        .put("choice", choice)
        .toString()
        .toByteArray(Charsets.UTF_8)
    }

    private fun isLiveId(id: String): Boolean =
      MirrorMirrorGrant.isLowercaseUUID(id) && id != MirrorMirrorGrant.ZERO_UUID

    fun isPng(image: ByteArray): Boolean {
      if (image.size < PNG_SIGNATURE.size) return false
      return PNG_SIGNATURE.indices.all { image[it] == PNG_SIGNATURE[it] }
    }

    fun isJpeg(image: ByteArray): Boolean {
      if (image.size < JPEG_SIGNATURE.size) return false
      return JPEG_SIGNATURE.indices.all { image[it] == JPEG_SIGNATURE[it] }
    }

    private fun asciiId(payload: ByteArray, offset: Int): String? {
      for (index in offset until offset + ID_BYTES) {
        if (payload[index].toInt() and 0xff > 0x7f) return null
      }
      val id = String(payload, offset, ID_BYTES, Charsets.US_ASCII)
      return id.takeIf { MirrorMirrorGrant.isLowercaseUUID(it) && it != MirrorMirrorGrant.ZERO_UUID }
    }

    /**
     * Decodes one window picture off the main thread by its magic: a PNG is
     * an icon, a JPEG a still. The caller already bounded the bytes, and no
     * shared image cache is involved.
     */
    fun decodeArtwork(image: ByteArray): Boolean =
      if (isJpeg(image)) decodeStill(image) else decodeIcon(image)

    /**
     * Decodes one window icon off the main thread. The caller already bounded
     * the bytes; the exact 96 by 96 size is checked before the real decode,
     * and no shared image cache is involved.
     */
    fun decodeIcon(image: ByteArray): Boolean {
      if (!isPng(image)) return false
      val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
      BitmapFactory.decodeByteArray(image, 0, image.size, bounds)
      if (bounds.outWidth != 96 || bounds.outHeight != 96) return false
      val bitmap: Bitmap = BitmapFactory.decodeByteArray(
        image, 0, image.size,
        BitmapFactory.Options().apply {
          inPreferredConfig = Bitmap.Config.ARGB_8888
          inScaled = false
          inSampleSize = 1
        },
      ) ?: return false
      val exact = bitmap.width == 96 && bitmap.height == 96
      bitmap.recycle()
      return exact
    }

    /**
     * Decodes one window still off the main thread. The caller already bounded
     * the bytes; only a JPEG is a still, and the picture must fit the 208 by
     * 132 thumbnail box. A JPEG carries a single frame, so the bounds check is
     * the whole gate before the real decode proves the body is whole.
     */
    fun decodeStill(image: ByteArray): Boolean {
      if (!isJpeg(image)) return false
      val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
      BitmapFactory.decodeByteArray(image, 0, image.size, bounds)
      if (bounds.outWidth !in 1..STILL_MAX_WIDTH || bounds.outHeight !in 1..STILL_MAX_HEIGHT) {
        return false
      }
      val bitmap: Bitmap = BitmapFactory.decodeByteArray(
        image, 0, image.size,
        BitmapFactory.Options().apply {
          inPreferredConfig = Bitmap.Config.ARGB_8888
          inScaled = false
          inSampleSize = 1
        },
      ) ?: return false
      val exact = bitmap.width in 1..STILL_MAX_WIDTH && bitmap.height in 1..STILL_MAX_HEIGHT
      bitmap.recycle()
      return exact
    }
  }
}
