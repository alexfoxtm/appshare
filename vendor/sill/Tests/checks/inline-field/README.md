# `inline-field`

**Checks:** Kind 203 keeps the device's composed segment live in the exact granted field. A native
field replaces only its own previous segment by selection, keeping the UTF-16 prefix and suffix
around the granted caret; corrections, deletion to empty and multiline (text areas only) apply, and
each `applied` carries revision + 1. Claude Desktop's fresh composer (value LF, caret 0, a no-op
AXSelectedText) takes whole-value writes that keep the LF, accepting only its measured readback (the
segment alone). An existing Claude draft can be granted on retap and rotation when the AX subtree
and attributed string show plain text, with no object replacements, controls other than LF or tab,
or trailing LF. Rewrites require the same text, uniform style and caret. They preserve the prefix
and suffix and send the new segment exactly. A local caret move rotates the grant. Attribute-only
changes refuse the rewrite, and unexpected normalization returns `unknown`.
For a verified Chrome text control, whole-value writes preserve the prefix and suffix and restore
the caret from the end of the value. A focused binding can retain its proof after a confirmed
deletion to empty. A freshly focused empty Chrome control cannot establish that proof.
The foreground editor verifies the selected text before delivering the changed part of the
device's own draft. Between keys it verifies the expected document and caret so a local caret
move stops the burst. It keeps adjacent rich content and the Mac's existing prefix intact. Its
grant covers single-line text that the Mac's keyboard layout can type with an unmodified or Shift key.
Duplicates in flight are ignored; stale revisions and foreign tokens are refused and keep the grant;
a change at the Mac rotates the token; focus loss, a revoked action, a failed setter or an unchanged
readback revoke it and never retry.

Negotiated Backspace: the grant carries `backspace` 1 only when the caller proves the peer opted in,
and a request's `backspace` (1 to 64) is refused without that proof or out of range. Each count
erases that many grapheme clusters of the Mac's own text before the segment (combining sequences,
emoji modifiers and LF each one), shrinking the prefix; the text stays the whole segment, and an
empty legacy edit never erases the prefix. An existing plain Claude draft erases to empty, its
structural LF accepted only for an empty target, then works as a fresh composer. A count past the
prefix stops at character 0 with the suffix kept; nothing to erase and the same segment is applied
with no write. Refused: a caret inside a cluster, malformed UTF-16, an erased U+FFFC, stale tokens
or revisions, rich content, focus change, and a Mac edit first (rotated). A concurrent edit during
verification or an extra LF is `unknown` and never replayed.

Rotation: a change at the Mac in the bound field (same exact field and focus epoch, focus proved,
nothing in flight) publishes once, the new grant or the omission, never an omission then a grant;
the negotiated grant names the token it `replaces`. A local caret move, at the start included, is
kept and rotated there. A focus-epoch change revokes, and a click's grant replaces nothing.

**Compiles:** The production inline editor and the kind 203 wire types with an isolated fake
field. No Accessibility, no OS permissions, no real app.
