# Source tracking and attribution

AppShare is developed and shipped under its own product identities. The reference revisions below record where development started. Developers can inspect later upstream changes for features and fixes. The app never fetches or installs code from these comparisons.

| Reference | Baseline | Upstream | Notices retained with source |
|---|---|---|---|
| Mac host and Apple viewer | 22ab5a3e36ca59cf08dcdc1587010a735ac87a28 | [Saffsanity/sill](https://github.com/Saffsanity/sill) | [Apache-2.0](vendor/sill/LICENSE) |
| Android viewer | 20ab07abd0688813456fc7d81286a29957f43bd5 | [aminehmida/sill-android](https://github.com/aminehmida/sill-android) | [Apache-2.0](vendor/sill-android/LICENSE) and [NOTICE](vendor/sill-android/NOTICE) |
| Microphone driver reference | dd9629ef97ab22031d74c8c1f1194cc2c6360b40 | [Glass](https://github.com/Ntarasiuk/glass) | [MIT](mic/LICENSE-Glass) |
| Mac Screen Sharing sign-in | 63107bd06d9e1f6136ff21aeda8cd62cbf0d433e | [novnc/noVNC](https://github.com/novnc/noVNC) | [MPL-2.0 and upstream notices](network/signin/THIRD_PARTY_NOTICES.txt) |

The Apple viewer and Android viewer use AppShare's existing scoped focus protocol (kind 207).

Run `./scripts/check-upstream.sh` to print comparisons. Review individual changes against AppShare’s app-only permissions and private device network before porting them. Update a baseline deliberately after recording what was adopted.

## Adopted changes

- 2026-11-27 — Adapted the hardware encoder size limit from [Saffsanity/sill#295](https://github.com/Saffsanity/sill/pull/295), head `8f5ab18fc12fd7867bcda21c310da31e78963cb7` (closes [#278](https://github.com/Saffsanity/sill/issues/278)). Before a hardware stream with a side over 4096 pixels, the Mac asks VideoToolbox once per size for a session that must be hardware. If none is made, the encoder and capture are held to 4096 pixels on the longer side with the shape kept (`EncoderLimit.held`), and one line says so, instead of VideoToolbox quietly handing back a software session. The software fallback's return probe is held the same way, and the window restart rule compares the size the stream asked for. The #122 rate cap is taken at the held size. With no encoder, the restart rule still compares 0×0 as before. Upstream's issue references are spelled as Saffsanity/sill links, and the new mutant labels are L1–L6 because the check already has an E1. The capture-scale README's duplicate Checks paragraph is merged as its own note asked. Not validated on a Mac whose hardware refuses 5K (upstream also lacked a 5K Intel iMac run).
- 2026-11-27 — Adapted the hardware stream rate cap from [Saffsanity/sill#122](https://github.com/Saffsanity/sill/pull/122), head `f1602fa83766b6336c3499394cdc6507fba10057`. `StreamRate.capped` keeps the devices' rate while the stream fits 520 MP/s and otherwise steps down through 90, 60, 48 and 30. The Mac's encoder and capture run at that rate, and the bitrate, the remote adaptive ceiling and the menu card follow it. `fps` stays the devices' rate for every restart rule, link judgement, Compact check and the virtual display. The software encoder keeps its own cap of 60. An away video target keeps its own bitrate. Skipped: the CI matrix edit (AppShare's CI reads check folders), upstream's CLAUDE.md log and the checks README table row (AppShare keeps a README per check).

- 2026-11-27 — Adapted [Saffsanity/sill#406](https://github.com/Saffsanity/sill/pull/406), head `cc8bc38320197a08fac5803da90f14dca4effd2a`. When Picture in Picture ends with the Apple viewer in the background, the viewer closes the session after a half-second return window and defers its existing reconnect until the app comes forward.

- 2026-11-26 — Adapted the unanswered keyframe request retry from [Saffsanity/sill#443](https://github.com/Saffsanity/sill/pull/443), head `2957a885`. The Mac retries after the existing queue checks allow it, with at least two seconds between requests for the same recovery. This covers viewers with and without receiver credit. AppShare retains its existing queue sizes, frame age limits, and healthy-peer protection.
- 2026-11-26 — [Saffsanity/sill#439](https://github.com/Saffsanity/sill/pull/439), head `a3effe57`. Ported TypedText.step(for:) so CR, LF and CRLF type Return; InputInjector classifies one Character at a time.
- 2026-11-25 — [Saffsanity/sill#432](https://github.com/Saffsanity/sill/pull/432), head `28c16f17`. Ported the frame queue age rule, keyframe recovery spacing, and per-viewer queue limits with AppShare's route and background handling. Adapted the pure checks.
- 2026-11-25 — [Saffsanity/sill#427](https://github.com/Saffsanity/sill/issues/427). Moved the initial away catalog icons and app list behind the first keyframe. Added Compact startup and live bitrate adaptation for paired AppShare viewers that opt in.
- 2026-11-25 — [Saffsanity/sill#405](https://github.com/Saffsanity/sill/pull/405) and [#370](https://github.com/Saffsanity/sill/issues/370). Added eligible external volumes to the whole-host app catalog and launch fallback.
- 2026-11-25 — [Saffsanity/sill#414](https://github.com/Saffsanity/sill/pull/414), [#418](https://github.com/Saffsanity/sill/pull/418), [#410](https://github.com/Saffsanity/sill/pull/410), and [#393](https://github.com/Saffsanity/sill/pull/393). Ported Hold, Then Drag for whole-host direct touch, portrait keyboard avoidance, the optional iPhone arrow row, and full-screen viewer Settings.
- 2026-11-25 — [aminehmida/sill-android@283f334a](https://github.com/aminehmida/sill-android/commit/283f334a). Ported LAN browser recovery and integrated it with AppShare's reconnect path.
- 2026-11-25 — [Saffsanity/sill#71](https://github.com/Saffsanity/sill/pull/71), head `e1a34dcbdf5a1e66411020b47ca73d971b867533`. Keep the current hardware encoder session after two consecutive short-lived replacements.
