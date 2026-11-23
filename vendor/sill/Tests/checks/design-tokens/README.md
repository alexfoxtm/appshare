# `design-tokens`

**Checks:** StreamProtocol's `AppShareDesign` (generated from AppShare's `design/tokens.json`) keeps
the design contract the Mac host and the iPhone/iPad viewer both read: every colour a neutral
(R = G = B) and the canvas pure black; text, supporting text and onAction legible on the surfaces
they sit on (7:1, 4.5:1); spacing on the 4/8/12/16/24 scale; the text rail equal to gutter + icon
slot + icon gap; and the minimum targets at least 28 pt (Mac), 44 pt (iOS) and 48 dp (Android).
That the generated file matches the JSON is checked by AppShare's `scripts/design_tokens.py --check`.

**Compiles:** `Sources/StreamProtocol/DesignTokens.swift` with this folder's `main.swift`.
