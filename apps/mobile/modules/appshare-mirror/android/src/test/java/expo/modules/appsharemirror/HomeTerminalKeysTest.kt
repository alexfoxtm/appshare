package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The offline key table: exact bytes, both cursor keys modes and modifiers. */
class HomeTerminalKeysTest {
  private val esc = "\u001b"

  private fun bytes(value: String?): String =
    value?.map { if (it.code < 0x20 || it.code == 0x7F) "\\x%02x".format(it.code) else it.toString() }
      ?.joinToString("") ?: "null"

  @Test
  fun `every fixed key has exact bytes in both cursor keys modes`() {
    val normal = mapOf(
      "up" to "${esc}[A", "down" to "${esc}[B", "right" to "${esc}[C", "left" to "${esc}[D",
      "esc" to esc, "tab" to "\t", "tilde" to "~", "pipe" to "|", "slash" to "/", "dash" to "-",
    )
    val application = normal + mapOf(
      "up" to "${esc}OA", "down" to "${esc}OB", "right" to "${esc}OC", "left" to "${esc}OD",
    )
    for ((key, expected) in normal) {
      assertEquals("normal $key", bytes(expected), bytes(HomeTerminalKeys.base(key, false)))
      assertEquals(
        "application $key", bytes(application.getValue(key)),
        bytes(HomeTerminalKeys.base(key, true)),
      )
    }
    for (key in listOf("cmd", "ctrl", "clear", "keyboard")) {
      assertNull("action $key", HomeTerminalKeys.base(key, false))
    }
  }

  @Test
  fun `modifiers apply to the next key in both modes`() {
    for (application in listOf(false, true)) {
      val up = HomeTerminalKeys.base("up", application)!!
      val down = HomeTerminalKeys.base("down", application)!!
      assertEquals("ctrl up $application", "${esc}[1;5A", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.CTRL, up))
      assertEquals("meta up $application", "${esc}[1;3A", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.META, up))
      assertEquals("ctrl down $application", "${esc}[1;5B", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.CTRL, down))
    }
    assertEquals("${esc}[1;3D", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.META, "${esc}[D"))
    assertEquals("${esc}[1;5C", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.CTRL, "${esc}OC"))
    assertEquals("\u0001", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.CTRL, "a"))
    assertEquals("${esc}a", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.META, "a"))
    assertEquals("\t", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.CTRL, "\t"))
    assertEquals("${esc}\t", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.META, "\t"))
    assertNull("meta v swallowed", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.META, "v"))
    assertEquals("\u0016", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.CTRL, "v"))
    assertEquals("no modifier", "${esc}[A", HomeTerminalKeys.apply(HomeTerminalKeys.Modifier.NONE, "${esc}[A"))
  }

  @Test
  fun `modifier presses arm replace and release`() {
    var modifier = HomeTerminalKeys.toggled(HomeTerminalKeys.Modifier.NONE, "cmd")
    assertEquals(HomeTerminalKeys.Modifier.META, modifier)
    modifier = HomeTerminalKeys.toggled(modifier, "cmd")
    assertEquals(HomeTerminalKeys.Modifier.NONE, modifier)
    modifier = HomeTerminalKeys.toggled(modifier, "ctrl")
    assertEquals(HomeTerminalKeys.Modifier.CTRL, modifier)
    modifier = HomeTerminalKeys.toggled(modifier, "cmd")
    assertEquals(HomeTerminalKeys.Modifier.META, modifier)
    modifier = HomeTerminalKeys.toggled(modifier, "ctrl")
    assertEquals(HomeTerminalKeys.Modifier.CTRL, modifier)
    modifier = HomeTerminalKeys.toggled(modifier, "ctrl")
    assertEquals(HomeTerminalKeys.Modifier.NONE, modifier)
  }

  @Test
  fun `ctrl mapping matches xterm`() {
    val table = mapOf(
      "a" to "\u0001", "z" to "\u001a", "@" to "\u0000", " " to "\u0000", "[" to esc,
      "\\" to "\u001c", "]" to "\u001d", "^" to "\u001e", "_" to "\u001f", "?" to "\u007f",
      "1" to "1",
    )
    for ((input, expected) in table) {
      assertEquals("ctrl $input", bytes(expected), bytes(HomeTerminalKeys.applyCtrl(input)))
    }
    // An IME can commit a whole word while Ctrl is armed: only the first
    // character gains the modifier and the suffix must survive.
    assertEquals("\u0001bc", HomeTerminalKeys.applyCtrl("abc"))
    assertEquals("\u0000bc", HomeTerminalKeys.applyCtrl(" bc"))
    assertEquals("1bc", HomeTerminalKeys.applyCtrl("1bc"))
  }
}
