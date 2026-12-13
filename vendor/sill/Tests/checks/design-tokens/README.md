# `design-tokens`

**Checks:** StreamProtocol's `AppShareDesign` (generated from AppShare's `design/tokens.json` v2) keeps
the design contract the Mac host and the iPhone/iPad viewer both read: hue only in the brand (Tide)
and status scales, the gray scale and the v1 names neutral, the canvas pure black and the v1 names
aliasing their v2 roles; text, tertiary text, brand text, status words, badge labels and labels on
solid fills legible on what they sit on (7:1, 4.5:1), the focus ring at 3:1; spacing on the
4/8/12/16/24/32/48 scale and radii on the 4-point grid; the text rail equal to gutter + icon slot +
icon gap; minimum targets of at least 28 pt (Mac), 44 pt (iOS) and 48 dp (Android), with the default
button and code cell at full target; growing component, motion and type-role steps.
That the generated file matches the JSON is checked by AppShare's `scripts/design_tokens.py --check`.

**Compiles:** `Sources/StreamProtocol/DesignTokens.swift` with this folder's `main.swift`.
