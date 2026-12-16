package expo.modules.appsharemirror

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.util.Base64
import org.json.JSONObject

/** One icon crossing to JavaScript: the choice it belongs to and a bounded PNG data URI. */
data class MirrorWindowArtwork(
  val offerId: String,
  val choiceId: String,
  val kind: String,
  val uri: String,
)

/** One kind 215 icon the phone kept: its choice and the exact PNG bytes. */
data class MirrorWindowArtworkIcon(
  val choiceId: String,
  val payloadBytes: Int,
  val png: ByteArray,
) {
  override fun equals(other: Any?): Boolean =
    other is MirrorWindowArtworkIcon && choiceId == other.choiceId &&
      payloadBytes == other.payloadBytes && png.contentEquals(other.png)

  override fun hashCode(): Int = (choiceId.hashCode() * 31 + payloadBytes) * 31 + png.contentHashCode()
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
  /** Choice ids reserved or accepted: at most one icon per choice. */
  val received = mutableSetOf<String>()
  /** Payload bytes reserved or accepted, never above [MAX_TOTAL]. */
  var totalBytes = 0
    private set
  /** Accepted icons in arrival order, as the facade serves them. */
  val accepted = mutableListOf<MirrorWindowArtwork>()
  private var asked: Pair<String, String>? = null

  /**
   * Starts a list, or repeats it. True only for a new list, which resets the
   * icons; a repeat keeps them. A rotated generation may ask again.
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

  /** The one ask for this list, or null when this generation was already asked. */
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
   * Validates one kind 215 body and reserves its choice and bytes before the
   * asynchronous decode; [release] gives both back when the image is bad.
   */
  fun reserve(payload: ByteArray): MirrorWindowArtworkIcon? {
    if (payload.size < ID_BYTES * 2 + PNG_SIGNATURE.size) return null
    if (payload.size > MAX_PAYLOAD || totalBytes + payload.size > MAX_TOTAL) return null
    val offer = asciiId(payload, 0) ?: return null
    val choice = asciiId(payload, ID_BYTES) ?: return null
    if (offer != this.offer || choice !in choices || choice in received) return null
    val png = payload.copyOfRange(ID_BYTES * 2, payload.size)
    if (png.size > MAX_IMAGE || !isPng(png)) return null
    received += choice
    totalBytes += payload.size
    return MirrorWindowArtworkIcon(choice, payload.size, png)
  }

  /**
   * Keeps a decoded icon under the reservation [reserve] made. Returns what to
   * publish, or null when the list moved and the icon is dropped.
   */
  fun commit(icon: MirrorWindowArtworkIcon): MirrorWindowArtwork? {
    val offer = offer ?: return null
    if (icon.choiceId !in received || accepted.any { it.choiceId == icon.choiceId }) return null
    val artwork = MirrorWindowArtwork(
      offerId = offer,
      choiceId = icon.choiceId,
      kind = "icon",
      uri = "data:image/png;base64," + Base64.getEncoder().encodeToString(icon.png),
    )
    accepted += artwork
    return artwork
  }

  /** A failed decode drops the icon; the choice and its bytes are free again. */
  fun release(icon: MirrorWindowArtworkIcon) {
    if (!received.remove(icon.choiceId)) return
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
  }

  companion object {
    /** The transport refuses anything above this before allocating. */
    const val MAX_PAYLOAD = 65_536
    const val MAX_IMAGE = 16_384
    const val MAX_TOTAL = 262_144
    const val ID_BYTES = 36
    val PNG_SIGNATURE = byteArrayOf(
      0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    )

    /**
     * Kind 202 `artwork`: exactly four string keys, at most 512 bytes. No
     * reply, no error and no end marker; an older Mac drops it and choose
     * still works. Only two canonical nonzero UUIDs that differ compose one.
     */
    fun request(offer: String, generation: String): ByteArray? {
      if (!MirrorMirrorGrant.isLowercaseUUID(offer) || offer == MirrorMirrorGrant.ZERO_UUID) return null
      if (!MirrorMirrorGrant.isLowercaseUUID(generation) || generation == MirrorMirrorGrant.ZERO_UUID) {
        return null
      }
      if (offer == generation) return null
      return JSONObject()
        .put("action", "artwork")
        .put("kind", "icon")
        .put("offer", offer)
        .put("generation", generation)
        .toString()
        .toByteArray(Charsets.UTF_8)
    }

    fun isPng(image: ByteArray): Boolean {
      if (image.size < PNG_SIGNATURE.size) return false
      return PNG_SIGNATURE.indices.all { image[it] == PNG_SIGNATURE[it] }
    }

    private fun asciiId(payload: ByteArray, offset: Int): String? {
      for (index in offset until offset + ID_BYTES) {
        if (payload[index].toInt() and 0xff > 0x7f) return null
      }
      val id = String(payload, offset, ID_BYTES, Charsets.US_ASCII)
      return id.takeIf { MirrorMirrorGrant.isLowercaseUUID(it) && it != MirrorMirrorGrant.ZERO_UUID }
    }

    /**
     * Decodes one window icon off the main thread. The caller already bounded
     * the bytes; the exact 96 by 96 size is checked before the real decode,
     * and no shared image cache is involved.
     */
    fun decodeIcon(image: ByteArray): Boolean {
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
  }
}
