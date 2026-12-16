package expo.modules.appsharemirror

import java.util.Base64
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], manifest = Config.NONE)
class MirrorWindowArtworkTest {
  private val offer = "11111111-1111-4111-8111-111111111112"
  private val generation = "22222222-2222-4222-8222-222222222223"
  private val rotated = "22222222-2222-4222-8222-222222222224"
  private val choice = "33333333-3333-4333-8333-333333333334"
  private val other = "44444444-4444-4444-8444-444444444445"
  private val signature = MirrorWindowArtworkStore.PNG_SIGNATURE

  private fun fakePng(extra: Int = 64): ByteArray = signature + ByteArray(extra) { 0x5A }

  private fun body(
    offer: String = this.offer,
    choice: String = this.choice,
    image: ByteArray,
  ): ByteArray = offer.toByteArray(Charsets.US_ASCII) + choice.toByteArray(Charsets.US_ASCII) + image

  // Real 96x96 and 95x96 RGBA PNGs, made once off-device and kept as bytes.
  private val png96 = Base64.getDecoder().decode(
    "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAAn0lEQVR42u3RMQ0AAAjAMDyhBZOYBBkkpMcMrJFdo7vCBAAABACAAAAQAAACAEAAAAgAAAEAIAAABACAAAAQAAACAEAAAAgAAAEAIAAABACAAAAQAAACAEAAAAgAAAEAIAAABACAAAAQAAACAEAAAAgAAAEAAMAEAAAEAIAAABAAAAIAQAAACAAAAQAgAAAEAIAAABAAAAIAQAAACMCHFgOM6JNaYnmzAAAAAElFTkSuQmCC",
  )
  private val png95 = Base64.getDecoder().decode(
    "iVBORw0KGgoAAAANSUhEUgAAAF8AAABgCAYAAAB7YK6NAAAAmUlEQVR42u3QQREAAAQAMJ1kUVJJSrjz2WMFFtk1/AgJ8uUjXz7y5SNfPvLlI18+8uUjXz7y5SNfPvLly0e+fOTLR7585MtHvnzky0e+fOTLR7585MuXj3z5yJePfPnIl498+ciXj3z5yJePfPnIly9fhHz5yJePfPnIl498+ciXj3z5yJePfPnIly9fgnz5yJePfPnIl8+dBdJTFjON4F0zAAAAAElFTkSuQmCC",
  )

  @Test
  fun requestCarriesExactlyTheFourKeysAndOnlyForTwoLiveIds() {
    val ask = checkNotNull(MirrorWindowArtworkStore.request(offer, generation))
    assertTrue(ask.size <= 512)
    val json = JSONObject(ask.toString(Charsets.UTF_8))
    assertEquals(setOf("action", "kind", "offer", "generation"), json.keys().asSequence().toSet())
    assertEquals("artwork", json.getString("action"))
    assertEquals("icon", json.getString("kind"))
    assertEquals(offer, json.getString("offer"))
    assertEquals(generation, json.getString("generation"))
    assertArrayEquals(ask, MirrorWindowArtworkStore.request(offer, generation))

    assertNull("the offer itself is never the generation", MirrorWindowArtworkStore.request(offer, offer))
    assertNull(MirrorWindowArtworkStore.request(offer, MirrorMirrorGrant.ZERO_UUID))
    assertNull(MirrorWindowArtworkStore.request(MirrorMirrorGrant.ZERO_UUID, generation))
    assertNull(MirrorWindowArtworkStore.request("NOT-A-UUID", generation))
    val withLetters = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    assertNotNull(MirrorWindowArtworkStore.request(withLetters, generation))
    assertNull(MirrorWindowArtworkStore.request(withLetters.uppercase(), generation))
  }

  @Test
  fun askHappensOncePerListAndAgainOnlyForARotatedGeneration() {
    val store = MirrorWindowArtworkStore()
    assertTrue(store.begin(offer, generation, listOf(choice)))
    assertNotNull(store.ask())
    assertNull("no second ask for the same list", store.ask())
    assertFalse(store.begin(offer, generation, listOf(choice)))
    assertNull(store.ask())
    store.begin(offer, rotated, listOf(choice))
    assertNotNull("a rotated generation may ask again", store.ask())

    val empty = MirrorWindowArtworkStore()
    empty.begin(offer, generation, emptyList())
    assertNull("nothing to ask for an empty list", empty.ask())
  }

  @Test
  fun everyBadBodyIsDroppedAndReservesNothing() {
    val store = MirrorWindowArtworkStore()
    store.begin(offer, generation, listOf(choice))

    assertNull("another offer", store.reserve(body(offer = other, image = fakePng())))
    assertNull("another choice", store.reserve(body(choice = other, image = fakePng())))
    assertNull("shorter than an id pair and a PNG", store.reserve(body(image = signature.copyOf(4))))
    assertNull("no PNG signature", store.reserve(body(image = ByteArray(64))))
    assertNull(
      "over one image",
      store.reserve(body(image = signature + ByteArray(MirrorWindowArtworkStore.MAX_IMAGE) { 0x5A })),
    )
    assertNull(
      "over the transport bound",
      store.reserve(body(image = signature + ByteArray(MirrorWindowArtworkStore.MAX_PAYLOAD) { 0x5A })),
    )

    val first = checkNotNull(store.reserve(body(image = fakePng())))
    assertNull("at most one per choice", store.reserve(body(image = fakePng())))
    store.release(first)
    assertNotNull("a released choice is free again", store.reserve(body(image = fakePng())))
  }

  @Test
  fun theTotalBoundsTheBatchNotOneIconAtATime() {
    val store = MirrorWindowArtworkStore()
    val many = (0 until 16).map { "33333333-3333-4333-8333-3333333333%02x".format(it) }
    store.begin(offer, generation, many)
    val big = signature + ByteArray(MirrorWindowArtworkStore.MAX_IMAGE - signature.size) { 0x5A }
    val kept = many.count { store.reserve(body(choice = it, image = big)) != null }
    assertEquals("15 x 16,456 fits 262,144; the 16th does not", 15, kept)
    assertTrue(store.totalBytes <= MirrorWindowArtworkStore.MAX_TOTAL)
  }

  @Test
  fun commitServesADrawableDataUriAndClearForgetsEverything() {
    val store = MirrorWindowArtworkStore()
    store.begin(offer, generation, listOf(choice))
    val icon = checkNotNull(store.reserve(body(image = fakePng())))
    store.commit(icon)
    assertEquals(1, store.accepted.size)
    val artwork = store.accepted[0]
    assertEquals(offer, artwork.offerId)
    assertEquals(choice, artwork.choiceId)
    assertEquals("icon", artwork.kind)
    val prefix = "data:image/png;base64,"
    assertTrue(artwork.uri.startsWith(prefix))
    assertArrayEquals(icon.png, Base64.getDecoder().decode(artwork.uri.removePrefix(prefix)))

    store.clear()
    assertNull(store.offer)
    assertTrue(store.accepted.isEmpty())
    assertEquals(0, store.totalBytes)
    assertTrue(store.received.isEmpty())
    assertNull("nothing after clear", store.reserve(body(image = fakePng())))

    store.begin(offer, generation, listOf(choice))
    store.commit(checkNotNull(store.reserve(body(image = fakePng()))))
    store.begin(other, generation, listOf(choice))
    assertTrue("a new list drops the old icons", store.accepted.isEmpty())
  }

  @Test
  fun decodeIsExactlyNinetySixByNinetySix() {
    assertTrue(MirrorWindowArtworkStore.decodeIcon(png96))
    assertFalse(MirrorWindowArtworkStore.decodeIcon(png95))
    assertFalse(MirrorWindowArtworkStore.decodeIcon(fakePng()))
  }
}
