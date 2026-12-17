# Typing on iOS

Text you type on an iPhone or iPad goes into the focused Mac field as finished text, not as a stream of half-typed pieces.

## What changed in 0.7.0

- Finished text is sent when you finish it. The Mac field receives the words you meant, not each intermediate keystroke.
- A replacement is repaired instead of the whole composition being sent again. When autocorrect, dictation, or a selection replaces part of what you typed, AppShare fixes that part on the Mac.

You do not have to do anything differently. Type in a supported field with the device keyboard, and use autocorrect or dictation as usual.

## If a field does not take text

Some Chromium and Electron editors accept only characters available with one key or Shift on the Mac's keyboard layout. If a field ignores your text, try the Mac's own keyboard layout, or type the characters with the on-screen key row.

## Related

- [Paste into the Terminal](./terminal-paste.md)
