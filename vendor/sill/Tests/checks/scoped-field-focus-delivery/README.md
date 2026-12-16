# `scoped-field-focus-delivery`

**Checks:** A Mirror field hint end to end, synthetically. The Hello tags a viewer
advertises (generation 2 field focus, Mirror focus, the tap echo), the WindowList
metadata a Mac sends back (`viewerModes.mirror.fieldTap` 1 beside the control and
picture scopes), and the app's older grant reader that silently drops the tag.
Then the viewer's tagged left-button release, the host's `ScopedFieldTap`
verification (accepted token, wrong scope, press, untagged, upper case), and
`ScopedFocusSampler` over a blank `NSTextField`'s real Accessibility shape (the
field editor is the focused element, inset inside the field's bezel): a tap in
the editor sends one `text` hint with its frame and the release's token, a tap on
the field's padding sends nothing while the click still lands, a secure field
sends `secure` with no token, a re-tap answers its own token, a refused release
sends nothing. The editor classification's own filters are driven directly: a
field exposing only range and focus with AppKit's text-view markers is not a
typing editor, while a settable selected text or a marker-free web editor is.
Then the kind 207 wire, the viewer's rule (`mirrorHintAnswersLatestTap`: only the
hint echoing the latest tap on its grant and picture opens the keyboard), the
native reader's filters (engaged, control scope, increasing sequence, a
committed unexpired tap for text), and the stamped editing key that comes back.

**Compiles:** the wire types in `module.txt` (Hello, WindowList and its Mirror
metadata, `ScopedFieldFocus`, `ScopedFieldTap`, `ScopedFieldEdit`,
`InputEvent`), the pure `ScopedFocusSampler`, `ScopedPopupClick`'s editor
classification, and `ScopedPublication`, as one module, and this folder's
`main.swift`. `run.sh --mutants` runs `mutants.py`.

## Why a blank NSTextField clicks but opens no keyboard

A click is injected into the Mac whatever the keyboard does; the phone's keyboard
is a separate decision. In Full Screen Mirror it opens only for a kind 207
`text` hint that the viewer accepts, and the viewer accepts one only when it
echoes the token of the person's latest tagged release (a Mac that advertises
`fieldTap`). On Duo the Mirror keyboard is the native reducer the app mounts
(`MirrorFocusKeyboard`, over `MirrorKeyboardBridge`), so that rule and the
reader in front of it are the ones that decide. The token is written only for a
release whose tap the focused-field sample can place inside the editor's
Accessibility frame. AppKit's focused
element for an `NSTextField` is the shared field editor, a text area inset in the
field's bezel (measured here: a 280x26 field has a 272x18 editor at +4,+4), so a
tap on the blank field's padding focuses the field and still injects the click,
but the sample keeps waiting for a point it never sees in the editor and the tap
expires with no token-bearing hint. Nothing else distinguishes a blank field
from a filled one on the Mac: the same editor answers for both, and its selected
text and value are settable. Two reader gaps compound it: a Mirror grant reader
that does not name `fieldTap` drops the tag (unknown JSON keys are ignored), so
the viewer keeps a conservative or, in the native reader, an inert path; and a
field that exposes only range and focus with AppKit's text-view markers is
classified as not taking text, so its hint is `none`, which closes the keyboard
even though the click landed. Secure fields are a third case: kind 207 refuses a
token on `secure`, and a strict viewer treats `secure` as not editable.
