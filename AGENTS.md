# Repository Guidelines

Use Codex Sol 6.2 (`gpt-6.2-sol`), Grok 4.7 (`grok-4.7`, `reasoningEffort=high`) and Antigravity Gemini 4 Neon (`gemini-4-neon`) for implementation and fixes. Codex Astra (`gpt-6.2-astra`) independently reviews the code and verification evidence. Neon can also review changes it did not implement. Claude Opus critiques the approach and remaining risks. Review and critique are read-only. The implementers address material findings before re-review.

AppShare builds on two pinned Apache-2.0 source trees. Work on the Mac host or iPad client in `vendor/sill`, and on Galaxy Fold support in `vendor/sill-android`. Preserve required legal notices and keep upstream revision tracking in UPSTREAMS.md. Keep AppShare’s own wire format consistent across its clients and negotiate extensions before sending them. Do not restore legacy discovery or pairing identifiers.

Use design/tokens.json for shared colors, spacing, button targets, field insets and alignment. AppShare-owned screens use pure black (#000000), graphite surfaces and white text. Align related controls by their text, icon and trailing-action columns. Limit device acceptance to Mac, 13-inch iPad Pro, Galaxy Fold and the foldable iPhone.

Use the root README for build commands and `docs/QUALIFICATION.md` for source revisions and qualification scope. The historical WebRTC architecture is not the active transport contract. Use disposable synthetic windows, audio, identities and clipboard data for tests. Keep official installations, system permissions and real device sessions separate from the test fixture.

Keep AppShare’s release version in `VERSION` aligned with the chosen Sill release. Use the AppShare build entry points to reserve a higher build number for every new Mac, iPad, and Android package. Check the number inside the artifact before handing it off or installing it. Reinstalling an existing package or renewing its signing profile keeps the package’s original build number.
