package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Synthetic offline vectors for the Home Terminal's one-shot Ctrl mapping.
 * No view, session or device is involved.
 */
class HomeTerminalKeymapTest {
  @Test
  fun aMultiCharacterCommitKeepsEverythingAfterTheMappedFirstCharacter() {
    // An IME can commit a whole word while Ctrl is armed; only the first
    // character gains the modifier and the suffix must survive (as on iOS).
    assertEquals("\u0001bc", HomeTerminalKeymap.applyCtrl("abc"))
    assertEquals("\u0001BC", HomeTerminalKeymap.applyCtrl("aBC"))
    assertEquals("\u0000bc", HomeTerminalKeymap.applyCtrl(" bc"))
    assertEquals("\u001bbc", HomeTerminalKeymap.applyCtrl("[bc"))
    assertEquals("\u007fbc", HomeTerminalKeymap.applyCtrl("?bc"))
  }

  @Test
  fun anUnmappedFirstCharacterLeavesTheWholeCommitUntouched() {
    assertEquals("1bc", HomeTerminalKeymap.applyCtrl("1bc"))
    assertEquals("", HomeTerminalKeymap.applyCtrl(""))
  }
}
