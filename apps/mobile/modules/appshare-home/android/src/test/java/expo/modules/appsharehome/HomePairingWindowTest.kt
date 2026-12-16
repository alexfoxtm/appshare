package expo.modules.appsharehome

import expo.modules.appsharenetwork.PairingHinge
import expo.modules.appsharenetwork.PairingRect
import expo.modules.appsharenetwork.pairingLayout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class HomePairingWindowTest {
  @Test fun emptyDiscoveryIsNone() {
    assertEquals("none", chooseWindowFailure(uncertain = false, selected = false, candidates = 0))
  }

  @Test fun visibleCandidatesAreExpiredNotNone() {
    assertEquals("expired", chooseWindowFailure(uncertain = false, selected = false, candidates = 2))
  }

  @Test fun chosenMacWithoutScanIsExpired() {
    assertEquals("expired", chooseWindowFailure(uncertain = false, selected = true, candidates = 1))
  }

  @Test fun uncertainAttemptWins() {
    assertEquals("unconfirmed", chooseWindowFailure(uncertain = true, selected = true, candidates = 1))
  }

  @Test fun posturesKeepEveryViewportClearOfTheHinge() {
    val flat = pairingLayout(1000, 900, hinge = null, cancelHeight = 100, showPreview = true)
    assertEquals(PairingRect(0, 0, 1000, 533), flat.preview)
    assertEquals(PairingRect(0, 533, 1000, 800), flat.sheet)
    assertEquals(PairingRect(0, 800, 1000, 900), flat.cancel)

    val tabletop = pairingLayout(
      width = 1000,
      height = 800,
      hinge = PairingHinge(0, 300, 1000, 320, vertical = false, separating = true),
      cancelHeight = 100,
      showPreview = true,
      clearance = 8,
      minPane = 48,
    )
    assertEquals(PairingRect(0, 0, 1000, 292), tabletop.preview)
    assertEquals(PairingRect(0, 328, 1000, 700), tabletop.sheet)
    assertEquals(PairingRect(0, 700, 1000, 800), tabletop.cancel)
    assertTrue(tabletop.preview.bottom <= 300)
    assertTrue(tabletop.sheet.top >= 320)

    // Left page 0..452, right page 528..1000. The instructions take the first
    // page, the side the Add Mac form sheet docks to; the preview faces them.
    val book = PairingHinge(460, 0, 520, 800, vertical = true, separating = true)
    val ltr = pairingLayout(1000, 800, book, 100, true, 8, 48, rtl = false)
    assertEquals(PairingRect(0, 0, 452, 700), ltr.sheet)
    assertEquals(PairingRect(0, 700, 452, 800), ltr.cancel)
    assertEquals(PairingRect(528, 0, 1000, 800), ltr.preview)

    val rtl = pairingLayout(1000, 800, book, 100, true, 8, 48, rtl = true)
    assertEquals(PairingRect(528, 0, 1000, 700), rtl.sheet)
    assertEquals(PairingRect(528, 700, 1000, 800), rtl.cancel)
    assertEquals(PairingRect(0, 0, 452, 800), rtl.preview)

    // Left page 0..892, right page 958..1000 (42 wide): too narrow for text.
    val narrow = pairingLayout(
      width = 1000,
      height = 800,
      hinge = PairingHinge(900, 0, 950, 800, vertical = true, separating = true),
      cancelHeight = 100,
      showPreview = true,
      clearance = 8,
      minPane = 48,
    )
    assertEquals(PairingRect(0, 0, 892, 466), narrow.preview)
    assertEquals(PairingRect(0, 466, 892, 700), narrow.sheet)
    assertEquals(PairingRect(0, 700, 892, 800), narrow.cancel)

    val hidden = pairingLayout(1000, 900, hinge = null, cancelHeight = 100, showPreview = false)
    assertEquals(PairingRect(0, 0, 0, 0), hidden.preview)
    assertEquals(PairingRect(0, 0, 1000, 800), hidden.sheet)
  }

  @Test fun foldStatesSplitOrStayInTheUsablePane() {
    val flat = pairingLayout(1000, 800, null, 100, true, 8, 48)
    assertEquals(PairingRect(0, 0, 1000, 466), flat.preview)
    assertEquals(PairingRect(0, 466, 1000, 700), flat.sheet)
    assertEquals(PairingRect(0, 700, 1000, 800), flat.cancel)

    val tabletop = pairingLayout(
      1000,
      800,
      PairingHinge(0, 300, 1000, 320, vertical = false, separating = true),
      100,
      true,
      8,
      48,
    )
    assertEquals(PairingRect(0, 0, 1000, 292), tabletop.preview)
    assertEquals(PairingRect(0, 328, 1000, 700), tabletop.sheet)
    assertEquals(PairingRect(0, 700, 1000, 800), tabletop.cancel)

    // A flat hinge still splits when it separates or fully occludes the display.
    val cases = listOf(
      Triple(
        "cleared or continuous fold",
        PairingHinge(0, 300, 1000, 320, vertical = false),
        flat,
      ),
      Triple(
        "flat separating hinge",
        PairingHinge(0, 300, 1000, 320, vertical = false, separating = true),
        tabletop,
      ),
      Triple(
        "flat fully occluding hinge",
        PairingHinge(0, 300, 1000, 320, vertical = false, occluding = true),
        tabletop,
      ),
    )
    for ((case, hinge, expected) in cases) {
      assertEquals(case, expected, pairingLayout(1000, 800, hinge, 100, true, 8, 48))
    }

    // Hinge along the bottom edge: Cancel stays in the pane above it.
    val low = pairingLayout(
      1000,
      800,
      PairingHinge(0, 752, 1000, 800, vertical = false, separating = true),
      48,
      true,
      8,
      48,
    )
    assertEquals(PairingRect(0, 0, 1000, 469), low.preview)
    assertEquals(PairingRect(0, 469, 1000, 704), low.sheet)
    assertEquals(PairingRect(0, 704, 1000, 752), low.cancel)
  }
}
