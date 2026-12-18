**A Mac tile's words grow and wrap at accessibility text sizes (2026-12-18, branch `issue-169-tile-text` from main at 51e5612).**

## What and why

#169: on the Duo cover at an accessibility text size, a Mac tile's name and route stayed at 14 and
12 pt on one line, so a long Mac name was cut off. `ConnectScreen.macTile` (iOSClient/ContentView.swift)
now reads `typeSize.isAccessibilitySize` (the environment it already had): at ordinary sizes the
name and route keep 14 and 12 pt and one line; at an accessibility size they take that size through
scalable text styles (`subheadline` medium and `caption`) and drop the line limit, with
`fixedSize(horizontal: false, vertical: true)` so every wrapped line shows.

The picture band stays 92 pt, the list rows (`macRow`) are unchanged, and the tile keeps
`.accessibilityLabel(rowLabel(mac))`, so VoiceOver hears the row it always did.
`phoneApprovalSheet` is untouched (that is #168).

## Verified

`Tests/checks/tile-text` (new) reads `macTile`'s source: the 92 pt band, the accessibility test, no
text-size cap, the two conditional line limits, the two fixed sizes, 14/12 pt only in the ordinary
branch, the scalable accessibility branch, the row label, and that the phone approval sheet does not
take the change. It also has `swiftc -parse` read ContentView.swift. It exits 0, and
`Tests/checks/repo-rules` still holds (11 of 11).

## Untested for Noah

No simulator or device was opened (as asked), so the rendered Duo cover at an accessibility size
was not looked at; the check reads the source, not the layout.
