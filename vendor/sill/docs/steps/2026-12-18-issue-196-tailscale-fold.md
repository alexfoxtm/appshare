**Pair over Tailscale stays off the Duo fold (2026-12-18, branch `issue-196-tailscale-fold` from main at 34bfd0b).**

Issue #196. On the iPhone Duo's inner display, Pair over Tailscale opened as a system `.sheet` across the book fold and under the laptop number pad. The pairing peer now lives on `ConnectScreen`, and `EmbeddedPairingForm` is a card in the connect screen's column beside Add a Mac, the home card and Add a Local Address. It takes `ConnectLayout`: the leading page in the book pose, the room above the fold in the laptop pose, and the whole-screen column on the cover and open flat. On a short screen its live scanner sits beside the words and actions so the field, scanner, Pair and Cancel stay above the fold and above the pad. Cancel, Esc (`EscapeKey` plus `.cancelAction`) and the VoiceOver escape action cancel through `client.cancelPairing()`, a Tailscale disconnect cancels the open card, and a successful `.paired` phase still closes it. The Tailscale engine, peer rows, AddMacCard and the home card are unchanged.

## Verified

- `Tests/checks/tailscale-pairing-fold/run.sh`: 32 checks, 0 failed. Models ConnectLayout's placement at the Duo book, laptop, cover and flat sizes and reads the form wiring as source text.
- `Tests/checks/run-all.sh repo-rules approval-fold approval-modal windowed-connect-inset duo picker-cards tailscale-pairing-fold`: all passed.
- `swiftc -parse` on `EmbeddedNetworkSection.swift` and `ContentView.swift`.

## Untested

- On-device or simulator iPhone Duo book/laptop/cover run with the live scanner and number pad. No simulator was opened and no Xcode app build was started here.
