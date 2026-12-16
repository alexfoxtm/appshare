package expo.modules.appsharemirror

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The hardware keyboard's pure mapping: special keys, shortcut chords,
 * modifier bits and typing text. No view, lease, IME or wire.
 */
class MirrorHardwareKeyTest {
  @Test
  fun editingKeysMapToTheMacsOwnUsages() {
    assertEquals(MirrorHid.BACKSPACE, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_DEL))
    assertEquals(MirrorHid.DELETE_FORWARD, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_FORWARD_DEL))
    assertEquals(MirrorHid.TAB, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_TAB))
    assertEquals(MirrorHid.ESCAPE, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_ESCAPE))
    assertEquals(MirrorHid.RETURN, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_ENTER))
    assertEquals(MirrorHid.RETURN, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_NUMPAD_ENTER))
    assertEquals(MirrorHid.RIGHT, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_DPAD_RIGHT))
    assertEquals(MirrorHid.LEFT, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_DPAD_LEFT))
    assertEquals(MirrorHid.DOWN, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_DPAD_DOWN))
    assertEquals(MirrorHid.UP, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_DPAD_UP))
  }

  /** Home, End, Page Up/Down and F1-F12 were swallowed though the Mac answers them. */
  @Test
  fun navigationAndFunctionKeysMap() {
    assertEquals(MirrorHid.HOME, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_MOVE_HOME))
    assertEquals(MirrorHid.END, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_MOVE_END))
    assertEquals(MirrorHid.PAGE_UP, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_PAGE_UP))
    assertEquals(MirrorHid.PAGE_DOWN, MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_PAGE_DOWN))
    for (index in 0..11) {
      assertEquals(
        MirrorHid.F1 + index,
        MirrorHardwareKey.specialUsage(KeyEvent.KEYCODE_F1 + index),
      )
    }
  }

  @Test
  fun keysTheMirrorDoesNotSendHaveNoSpecialUsage() {
    for (keyCode in listOf(
      KeyEvent.KEYCODE_A, KeyEvent.KEYCODE_SPACE, KeyEvent.KEYCODE_BACK,
      KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_CTRL_LEFT, KeyEvent.KEYCODE_META_LEFT,
    )) {
      assertNull(MirrorHardwareKey.specialUsage(keyCode))
    }
  }

  @Test
  fun chordKeysUseTheMacsPrintables() {
    assertEquals(4, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_A))
    assertEquals(29, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_Z))
    assertEquals(6, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_C))
    assertEquals(30, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_1))
    assertEquals(38, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_9))
    assertEquals(39, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_0))
    assertEquals(MirrorHid.SPACE, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_SPACE))
    assertEquals(45, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_MINUS))
    assertEquals(46, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_EQUALS))
    assertEquals(47, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_LEFT_BRACKET))
    assertEquals(48, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_RIGHT_BRACKET))
    assertEquals(51, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_SEMICOLON))
    assertEquals(52, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_APOSTROPHE))
    assertEquals(53, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_GRAVE))
    assertEquals(54, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_COMMA))
    assertEquals(55, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_PERIOD))
    assertEquals(56, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_SLASH))
    assertEquals(49, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_BACKSLASH))
    assertEquals(0, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_VOLUME_UP))
    assertEquals(0, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_BACK))
    // A modifier is a field on the event, never a usage of its own.
    assertEquals(0, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_CTRL_LEFT))
    assertEquals(0, MirrorHardwareKey.chordUsage(KeyEvent.KEYCODE_META_LEFT))
  }

  @Test
  fun modifierBitsAreTheMacsOwn() {
    assertEquals(0L, MirrorHardwareKey.modifiers(0))
    assertEquals(MirrorHid.SHIFT, MirrorHardwareKey.modifiers(KeyEvent.META_SHIFT_ON))
    assertEquals(MirrorHid.CONTROL, MirrorHardwareKey.modifiers(KeyEvent.META_CTRL_ON))
    assertEquals(MirrorHid.OPTION, MirrorHardwareKey.modifiers(KeyEvent.META_ALT_ON))
    assertEquals(MirrorHid.COMMAND, MirrorHardwareKey.modifiers(KeyEvent.META_META_ON))
    assertEquals(
      MirrorHid.SHIFT or MirrorHid.CONTROL or MirrorHid.OPTION or MirrorHid.COMMAND,
      MirrorHardwareKey.modifiers(
        KeyEvent.META_SHIFT_ON or KeyEvent.META_CTRL_ON or
          KeyEvent.META_ALT_ON or KeyEvent.META_META_ON,
      ),
    )
  }

  @Test
  fun onlyControlAndMetaMakeAChord() {
    assertTrue(MirrorHardwareKey.isChord(KeyEvent.META_CTRL_ON))
    assertTrue(MirrorHardwareKey.isChord(KeyEvent.META_META_ON))
    assertTrue(MirrorHardwareKey.isChord(KeyEvent.META_CTRL_ON or KeyEvent.META_SHIFT_ON))
    assertFalse(MirrorHardwareKey.isChord(KeyEvent.META_SHIFT_ON))
    assertFalse(MirrorHardwareKey.isChord(KeyEvent.META_ALT_ON))
    assertFalse(MirrorHardwareKey.isChord(0))
  }

  /** AltGr is Alt with a printable result: it types, it is never a chord. */
  @Test
  fun altGrIsTextNotAChord() {
    assertTrue(MirrorHardwareKey.isAltGr(KeyEvent.META_ALT_ON, '@'.code))
    assertFalse(MirrorHardwareKey.isAltGr(KeyEvent.META_ALT_ON, 0))
    assertFalse(MirrorHardwareKey.isAltGr(0, '@'.code))
  }

  @Test
  fun textIsAPrintableCodePointOnly() {
    assertEquals("a", MirrorHardwareKey.text('a'.code))
    assertEquals("A", MirrorHardwareKey.text('A'.code))
    assertEquals("é", MirrorHardwareKey.text('é'.code))
    assertEquals("🙂", MirrorHardwareKey.text(0x1F642))
    assertNull(MirrorHardwareKey.text(0))
    assertNull(MirrorHardwareKey.text(0x80000000.toInt() or 0xB4)) // a dead accent key
    assertNull(MirrorHardwareKey.text(0x01)) // control-A: a shortcut
    assertNull(MirrorHardwareKey.text(0x08)) // backspace
    assertNull(MirrorHardwareKey.text(0x09)) // tab
    assertNull(MirrorHardwareKey.text(0x0A)) // line feed
    assertNull(MirrorHardwareKey.text(0x0D)) // return
    assertNull(MirrorHardwareKey.text(0x7F)) // delete
    assertNull(MirrorHardwareKey.text(0x2028)) // line separator
    assertNull(MirrorHardwareKey.text(0x2029)) // paragraph separator
    assertEquals("\u00A0", MirrorHardwareKey.text(0x00A0)) // a space, not a separator
  }
}
