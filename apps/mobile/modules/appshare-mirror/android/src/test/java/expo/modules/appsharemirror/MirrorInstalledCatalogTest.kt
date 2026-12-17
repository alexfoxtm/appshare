package expo.modules.appsharemirror

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The installed-app section stays outside the exact window choices, and the
 * open ask is the exact three-key kind 202 the Mac parses.
 */
class MirrorInstalledCatalogTest {
  private val request = "11111111-1111-4111-8111-111111111111"
  private val generation = "22222222-2222-4222-8222-222222222222"
  private val window = "33333333-3333-4333-8333-333333333333"
  private val installed = "44444444-4444-4444-8444-444444444444"
  private val offer = "55555555-5555-4555-8555-555555555555"

  private fun catalog(
    choice: String = """{"id":"$window","app":"Notes","title":"Notes"}""",
    windowPicker: String = """{"version":1,"state":"ready","offer":"$offer","catalog":"installed",
      "choices":[{"id":"$installed","app":"Safari","title":"Safari","kind":"installed",
        "detail":"Open & share","iconPNG":"aGVsbG8="}]}""",
  ) = """
    {"macName":"Mac","windows":[],"active":{"none":{}},"scopedWindow":true,
     "viewerModes":{"generation":"$generation","offered":["windows"],
       "singleWindow":{"version":2,"phase":"pending","request":"$request","choices":[$choice]}},
     "windowPicker":$windowPicker}
  """.trimIndent()

  @Test
  fun installedCatalogIsSeparateAndWindowChoicesStayThreeFields() {
    val list = parseMirrorWindowList(catalog().toByteArray())
    assertNotNull(list)
    assertEquals(listOf(MirrorInstalledApp(installed, "Safari", "aGVsbG8=")), list?.installedApps?.apps)
    assertEquals(offer, list?.installedApps?.offer)
    assertEquals(
      listOf(MirrorWindowChoice(window, "Notes", "Notes")),
      (list?.singleWindow as? MirrorSingleWindow.Pending)?.choices,
    )
    // A fourth field on a window choice still rejects the whole list.
    assertNull(
      parseMirrorWindowList(
        catalog(choice = """{"id":"$window","app":"Notes","title":"Notes","kind":"installed"}""")
          .toByteArray(),
      ),
    )
    // The running catalog is not the installed section.
    assertNull(
      parseMirrorWindowList(
        catalog(windowPicker = """{"state":"ready","catalog":"running","choices":[]}""").toByteArray(),
      )?.installedApps,
    )
    // A malformed installed row is no section, never a closed exact list.
    val malformed = parseMirrorWindowList(
      catalog(windowPicker = """{"catalog":"installed","choices":[{"id":"$installed","app":""}]}""")
        .toByteArray(),
    )
    assertNotNull(malformed)
    assertNull(malformed?.installedApps)
  }

  @Test
  fun openAskIsExactlyThreeStringKeys() {
    val payload = requireNotNull(mirrorInstalledOpenAsk(offer, installed))
    val json = JSONObject(payload.decodeToString())
    assertEquals(setOf("action", "offer", "id"), json.keys().asSequence().toSet())
    assertEquals("open", json.getString("action"))
    assertEquals(offer, json.getString("offer"))
    assertEquals(installed, json.getString("id"))
    // Canonical, nonzero and distinct only.
    for ((o, i) in listOf(
      offer.uppercase() to installed,
      offer to installed.uppercase(),
      MirrorMirrorGrant.ZERO_UUID to installed,
      offer to MirrorMirrorGrant.ZERO_UUID,
      offer to offer,
      "not-a-uuid" to installed,
    )) {
      assertNull(mirrorInstalledOpenAsk(o, i))
    }
  }
}
